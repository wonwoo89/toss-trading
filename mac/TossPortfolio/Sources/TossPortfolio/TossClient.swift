import Foundation

struct TossAPIError: LocalizedError {
    let status: Int
    let code: String?
    let message: String
    var errorDescription: String? { "토스 API 오류 (\(status))\(code.map { " [\($0)]" } ?? ""): \(message)" }
}

/// server/lib/auth.ts + toss-client.ts 의 Swift 포팅.
/// - 토큰 발급 single-flight, 만료 60초 전 갱신
/// - 401(expired/invalid-token) 1회 강제 갱신 후 재시도
/// - 429/5xx 는 Retry-After(또는 지수 백오프+jitter)로 최대 4회 재시도
actor TossClient {
    private let base = URL(string: "https://openapi.tossinvest.com")!
    private let creds: Credentials
    private var accountSeq: String?
    private let session: URLSession

    private var token: (value: String, expiresAt: Date)?
    private var tokenTask: Task<String, Error>?

    /// 포트폴리오·차트가 한 클라이언트(토큰 캐시)를 공유한다.
    static let shared: Result<TossClient, Error> = Result { TossClient(credentials: try Env.load()) }

    init(credentials: Credentials) {
        self.creds = credentials
        self.accountSeq = credentials.accountSeq
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 30
        self.session = URLSession(configuration: cfg)
    }

    // MARK: Token

    private func accessToken(force: Bool = false) async throws -> String {
        if !force, let t = token, Date() < t.expiresAt.addingTimeInterval(-60) { return t.value }
        if let task = tokenTask { return try await task.value }
        let task = Task { try await self.issueToken() }
        tokenTask = task
        defer { tokenTask = nil }
        return try await task.value
    }

    private func issueToken() async throws -> String {
        var attempt = 0
        while true {
            var req = URLRequest(url: base.appendingPathComponent("oauth2/token"))
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            var comps = URLComponents()
            comps.queryItems = [
                .init(name: "grant_type", value: "client_credentials"),
                .init(name: "client_id", value: creds.clientId),
                .init(name: "client_secret", value: creds.clientSecret),
            ]
            req.httpBody = comps.percentEncodedQuery?.data(using: .utf8)

            let (data, resp) = try await session.data(for: req)
            let http = resp as! HTTPURLResponse
            if http.statusCode == 200 {
                struct R: Decodable { let access_token: String; let expires_in: Double }
                let r = try JSONDecoder().decode(R.self, from: data)
                token = (r.access_token, Date().addingTimeInterval(r.expires_in))
                return r.access_token
            }
            if (http.statusCode == 429 || http.statusCode >= 500), attempt < 3 {
                try await Task.sleep(nanoseconds: UInt64(backoff(attempt, http) * 1_000_000_000))
                attempt += 1
                continue
            }
            token = nil
            let text = String(data: data, encoding: .utf8) ?? ""
            throw TossAPIError(status: http.statusCode, code: nil,
                               message: http.statusCode == 401
                               ? "토큰 발급 실패. client_id/secret 을 확인하세요. \(text)"
                               : "토큰 발급 실패: \(text)")
        }
    }

    private func backoff(_ attempt: Int, _ http: HTTPURLResponse) -> Double {
        let ra = (http.value(forHTTPHeaderField: "Retry-After") ?? http.value(forHTTPHeaderField: "X-RateLimit-Reset"))
            .flatMap(Double.init)
        let base = ra.map { min($0, 8) } ?? min(pow(2, Double(attempt)), 8)
        return base + Double.random(in: 0...min(base, 0.25))
    }

    // MARK: Requests

    func request(
        _ method: String = "GET",
        path: String,
        query: [String: String] = [:],
        body: Data? = nil,
        account: Bool = true,      // 시세 API 는 계좌 헤더가 필요 없다
        retryServerErrors: Bool = true,  // 주문 생성은 5xx 재시도 안 함(접수 여부 불명확 → 중복 위험)
        timeout: TimeInterval = 30       // 폴링은 짧게(8초) — 요청 하나가 걸려도 폴링 체인이 오래 멈추지 않게
    ) async throws -> Data {
        var comps = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query.sorted { $0.key < $1.key }.map { .init(name: $0.key, value: $0.value) } }
        let url = comps.url!

        var forceRefresh = false
        var authRetried = false
        var rateRetries = 0

        while true {
            let tok = try await accessToken(force: forceRefresh)
            forceRefresh = false

            var req = URLRequest(url: url)
            req.httpMethod = method
            req.timeoutInterval = timeout
            req.setValue("Bearer \(tok)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            if account, let seq = accountSeq { req.setValue(seq, forHTTPHeaderField: "X-Tossinvest-Account") }
            if let body {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = body
            }

            let (data, resp) = try await session.data(for: req)
            let http = resp as! HTTPURLResponse
            if (200..<300).contains(http.statusCode) { return data }

            struct Payload: Decodable { struct E: Decodable { let code: String?; let message: String? }; let error: E? }
            let payload = try? JSONDecoder().decode(Payload.self, from: data)
            let code = payload?.error?.code

            if !authRetried, http.statusCode == 401, code == "expired-token" || code == "invalid-token" {
                token = nil; forceRefresh = true; authRetried = true
                continue
            }
            if (http.statusCode == 429 || (retryServerErrors && http.statusCode >= 500)), rateRetries < 4 {
                try await Task.sleep(nanoseconds: UInt64(backoff(rateRetries, http) * 1_000_000_000))
                rateRetries += 1
                continue
            }
            throw TossAPIError(status: http.statusCode, code: code,
                               message: payload?.error?.message ?? "Toss API error")
        }
    }

    // MARK: Endpoints (portfolio)

    /// accountSeq 가 없으면 첫 계좌를 사용(웹앱의 기본 선택과 동일).
    func ensureAccount() async throws {
        guard accountSeq == nil else { return }
        struct Account: Decodable { let accountSeq: FlexNumber }
        let data = try await request(path: "api/v1/accounts")
        let list = try JSONDecoder().decode(Envelope<[Account]>.self, from: data).result
        guard let first = list.first?.accountSeq.value else {
            throw TossAPIError(status: 0, code: nil, message: "계좌를 찾지 못했습니다.")
        }
        accountSeq = String(Int(first))
    }

    static let pollTimeout: TimeInterval = 8

    func holdings() async throws -> [HoldingRaw] {
        try await ensureAccount()
        let data = try await request(path: "api/v1/holdings", timeout: Self.pollTimeout)
        return try JSONDecoder().decode(Envelope<HoldingsRaw>.self, from: data).result.items
    }

    func buyingPower() async throws -> Double? {
        let data = try await request(path: "api/v1/buying-power", query: ["currency": "USD"], timeout: Self.pollTimeout)
        return try JSONDecoder().decode(Envelope<BuyingPowerRaw>.self, from: data).result.cashBuyingPower?.value
    }

    func openOrders() async throws -> [OrderRaw] {
        let data = try await request(path: "api/v1/orders", query: ["status": "OPEN"], timeout: Self.pollTimeout)
        return try JSONDecoder().decode(Envelope<OrdersPageRaw>.self, from: data).result.orders
    }

    /// 누적(CLOSED) 주문 — 기간(KST, 주문 생성 시각 기준) + 커서 페이지네이션. ORDER_HISTORY 그룹(5 TPS).
    func orders(status: String, from: String? = nil, to: String? = nil, limit: Int = 50, cursor: String? = nil) async throws
        -> (orders: [OpenOrder], nextCursor: String?, hasNext: Bool)
    {
        try await ensureAccount()
        var q = ["status": status, "limit": String(limit)]
        if let from { q["from"] = from }
        if let to { q["to"] = to }
        if let cursor { q["cursor"] = cursor }
        let data = try await request(path: "api/v1/orders", query: q)
        let r = try JSONDecoder().decode(Envelope<OrdersPageRaw>.self, from: data).result
        return (r.orders.map(OpenOrder.init), r.nextCursor, (r.hasNext ?? false) && r.nextCursor != nil)
    }

    func order(id: String) async throws -> OpenOrder {
        try await ensureAccount()
        let data = try await request(path: "api/v1/orders/\(id)")
        return OpenOrder(try JSONDecoder().decode(Envelope<OrderRaw>.self, from: data).result)
    }

    func cancelOrder(_ orderId: String) async throws {
        try await ensureAccount()
        _ = try await request("POST", path: "api/v1/orders/\(orderId)/cancel", body: Data("{}".utf8))
    }

    // MARK: Endpoints (order form)

    func lastPrice(symbol: String) async throws -> Double? {
        struct P: Decodable { let symbol: String?; let lastPrice: FlexNumber? }
        let data = try await request(path: "api/v1/prices", query: ["symbols": symbol.uppercased()], account: false, timeout: Self.pollTimeout)
        let list = try JSONDecoder().decode(Envelope<[P]>.self, from: data).result
        return list.first?.lastPrice?.value
    }

    func sellableQuantity(symbol: String) async throws -> Double? {
        try await ensureAccount()
        struct S: Decodable { let sellableQuantity: FlexNumber? }
        let data = try await request(path: "api/v1/sellable-quantity", query: ["symbol": symbol.uppercased()])
        return try JSONDecoder().decode(Envelope<S>.self, from: data).result.sellableQuantity?.value
    }

    /// 미국 주식 수수료율(%) — 못 찾으면 nil(호출부가 기본값 사용).
    func usCommissionRatePercent() async throws -> Double? {
        try await ensureAccount()
        struct C: Decodable { let marketCountry: String?; let commissionRate: FlexNumber? }
        let data = try await request(path: "api/v1/commissions")
        let list = try JSONDecoder().decode(Envelope<[C]>.self, from: data).result
        return list.first { $0.marketCountry == "US" || $0.marketCountry == "USA" }?.commissionRate?.value
    }

    // MARK: Endpoints (stock info) — STOCK 그룹(5 TPS)

    func stocks(symbols: [String]) async throws -> [Stock] {
        struct S: Decodable { let symbol: String; let name: String?; let englishName: String?; let market: String?; let currency: String? }
        let data = try await request(path: "api/v1/stocks", query: ["symbols": symbols.joined(separator: ",")], account: false)
        return try JSONDecoder().decode(Envelope<[S]>.self, from: data).result.map {
            Stock(symbol: $0.symbol, name: $0.name ?? $0.symbol, englishName: $0.englishName ?? $0.name ?? $0.symbol,
                  market: $0.market ?? "", currency: $0.currency ?? "")
        }
    }

    func usMarketCalendar() async throws -> MarketCalendarRaw {   // MARKET_INFO 그룹(3 TPS)
        let data = try await request(path: "api/v1/market-calendar/US", account: false)
        return try JSONDecoder().decode(Envelope<MarketCalendarRaw>.self, from: data).result
    }

    func warnings(symbol: String) async throws -> [String] {
        struct W: Decodable { let warningType: String? }
        let data = try await request(path: "api/v1/stocks/\(symbol.uppercased())/warnings", account: false)
        return try JSONDecoder().decode(Envelope<[W]>.self, from: data).result.compactMap(\.warningType)
    }

    // MARK: Endpoints (orderbook) — MARKET_DATA 그룹(10 TPS)

    func orderbook(symbol: String) async throws -> (bids: [BookLevel], asks: [BookLevel], currency: String?) {
        struct E: Decodable { let price: FlexNumber?; let volume: FlexNumber? }
        struct R: Decodable { let bids: [E]?; let asks: [E]?; let currency: String? }
        let data = try await request(path: "api/v1/orderbook", query: ["symbol": symbol.uppercased()], account: false, timeout: Self.pollTimeout)
        let r = try JSONDecoder().decode(Envelope<R>.self, from: data).result
        func map(_ l: [E]?) -> [BookLevel] { (l ?? []).map { BookLevel(price: $0.price?.value ?? 0, quantity: $0.volume?.value ?? 0) } }
        return (map(r.bids), map(r.asks), r.currency)
    }

    func trades(symbol: String, count: Int = 30) async throws -> [TradeTick] {
        struct T: Decodable { let price: FlexNumber?; let volume: FlexNumber?; let timestamp: String? }
        let data = try await request(path: "api/v1/trades", query: ["symbol": symbol.uppercased(), "count": String(count)], account: false, timeout: Self.pollTimeout)
        return try JSONDecoder().decode(Envelope<[T]>.self, from: data).result.map {
            TradeTick(price: $0.price?.value ?? 0, quantity: $0.volume?.value ?? 0,
                      t: $0.timestamp.flatMap(CandleTime.parse) ?? 0)
        }
    }

    /// 실제 주문 접수. 429 만 재시도(서버가 처리하지 않은 요청), 5xx 는 접수 여부가 불명확하므로 재시도하지 않는다.
    func createOrder(_ payload: OrderPayload) async throws -> String {
        try await ensureAccount()
        struct R: Decodable { let orderId: String? }
        let body = try JSONEncoder().encode(payload)
        let data = try await request("POST", path: "api/v1/orders", body: body, retryServerErrors: false)
        return try JSONDecoder().decode(Envelope<R>.self, from: data).result.orderId ?? ""
    }
}
