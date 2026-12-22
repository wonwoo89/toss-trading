import Foundation
import SwiftUI

/// 보유 목록 정렬 방식(웹 HOLDINGS_SORT_OPTIONS 와 동일). 값이 없는 종목(수익률·손익 미제공)은 어느 정렬에서도
/// 맨 뒤, 동률은 평가금액 → 티커 순으로 정해 2초 폴링마다 행 순서가 뒤바뀌지 않게 한다.
enum HoldingsSort: String, CaseIterable, Identifiable {
    case marketValue, profitRateDesc, profitRateAsc, profitLoss, name
    var id: String { rawValue }
    var label: String {
        switch self {
        case .marketValue: "평가금액 순"
        case .profitRateDesc: "수익률 높은 순"
        case .profitRateAsc: "수익률 낮은 순"
        case .profitLoss: "평가손익 순"
        case .name: "이름 순"
        }
    }

    func sorted(_ holdings: [Holding]) -> [Holding] {
        func byMarketValue(_ a: Holding, _ b: Holding) -> Bool {
            let d = (a.marketValue ?? 0) - (b.marketValue ?? 0)
            return d != 0 ? d > 0 : a.symbol < b.symbol
        }
        /// nil/비유한 값은 맨 뒤. 같으면 nil 을 돌려 다음 기준(평가금액)으로 넘긴다.
        func compare(_ a: Double?, _ b: Double?, descending: Bool) -> Bool? {
            let av = a.flatMap { $0.isFinite ? $0 : nil }, bv = b.flatMap { $0.isFinite ? $0 : nil }
            switch (av, bv) {
            case (nil, nil): return nil
            case (nil, _): return false
            case (_, nil): return true
            case let (x?, y?): return x == y ? nil : (descending ? x > y : x < y)
            }
        }
        switch self {
        case .marketValue: return holdings.sorted(by: byMarketValue)
        case .profitRateDesc:
            return holdings.sorted { compare($0.profitLossRate, $1.profitLossRate, descending: true) ?? byMarketValue($0, $1) }
        case .profitRateAsc:
            return holdings.sorted { compare($0.profitLossRate, $1.profitLossRate, descending: false) ?? byMarketValue($0, $1) }
        case .profitLoss:
            return holdings.sorted { compare($0.profitLoss, $1.profitLoss, descending: true) ?? byMarketValue($0, $1) }
        case .name:
            return holdings.sorted { $0.symbol == $1.symbol ? byMarketValue($0, $1) : $0.symbol < $1.symbol }
        }
    }
}

@MainActor
final class PortfolioStore: ObservableObject {
    static let pollInterval: TimeInterval = 2   // 웹 HOLDINGS_POLL_MS

    @Published var holdings: [Holding] = []
    @Published var openOrders: [OpenOrder] = []
    @Published var buyingPower: Double?
    @Published var isRefreshing = false
    @Published var errorMessage: String?
    @Published var lastUpdated: Date?
    @Published var cancellingOrderId: String?
    @Published var hiddenSymbols: Set<String> {
        didSet { UserDefaults.standard.set(Array(hiddenSymbols), forKey: Self.hiddenKey) }
    }

    /// 보유 목록 정렬(UserDefaults 저장). 표시 순서만 바꾸고 holdings 저장 순서(평가금액 순)는 유지한다.
    @Published var holdingsSort: HoldingsSort {
        didSet { UserDefaults.standard.set(holdingsSort.rawValue, forKey: Self.sortKey) }
    }

    private static let hiddenKey = "hiddenSymbols"
    private static let sortKey = "holdingsSort"
    /// 미체결 목록이 갱신될 때마다 호출 — 접수/체결/취소 알림 감지용.
    var onOpenOrders: (([OpenOrder]) -> Void)?
    private var client: TossClient?
    private var pollTask: Task<Void, Never>?

    init() {
        hiddenSymbols = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? [])
        holdingsSort = UserDefaults.standard.string(forKey: Self.sortKey).flatMap(HoldingsSort.init(rawValue:)) ?? .marketValue
        switch TossClient.shared {
        case .success(let c): client = c
        case .failure(let e): errorMessage = e.localizedDescription
        }
        NotificationCenter.default.addObserver(forName: PollKick.name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restart() }
        }
    }

    // MARK: Derived (useSymbolTrading.portfolioTotals 와 동일 규칙)

    /// 보이는 보유 종목 — 선택한 정렬 순서. 번호 뱃지·Option+숫자 단축키도 이 순서를 따른다.
    var visibleHoldings: [Holding] {
        holdingsSort.sorted(holdings.filter { !hiddenSymbols.contains($0.symbol.uppercased()) })
    }
    var hiddenHoldings: [Holding] { holdings.filter { hiddenSymbols.contains($0.symbol.uppercased()) } }

    /// 총 투자 금액: 숨김 제외.
    var totalMarketValue: Double { visibleHoldings.reduce(0) { $0 + ($1.marketValue ?? 0) } }
    var totalProfitLoss: Double? {
        visibleHoldings.isEmpty ? nil : visibleHoldings.reduce(0) { $0 + ($1.profitLoss ?? 0) }
    }
    var totalProfitLossRate: Double? {
        let purchase = visibleHoldings.reduce(0) { $0 + ($1.purchaseAmount ?? 0) }
        guard purchase > 0, let pl = totalProfitLoss else { return nil }
        return pl / purchase
    }
    /// 총 계좌: 숨김 포함 전체 + 주문 가능 금액.
    var totalAccountValue: Double? {
        if buyingPower == nil && holdings.isEmpty { return nil }
        return (buyingPower ?? 0) + holdings.reduce(0) { $0 + ($1.marketValue ?? 0) }
    }

    // MARK: Polling

    func start() {
        guard pollTask == nil, client != nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: UInt64(Self.pollInterval * 1_000_000_000))
            }
        }
    }

    func stop() { pollTask?.cancel(); pollTask = nil }

    /// 활성화/잠자기 해제 시 체인을 끊고 다시 시작(멈춘 요청·늘어진 sleep 복구).
    func restart() {
        guard pollTask != nil else { return }
        pollTask?.cancel(); pollTask = nil
        isRefreshing = false
        start()
    }

    func refresh() async {
        guard let client, !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        do {
            // 계좌 단위 rate limit(1 TPS)을 고려해 순차 호출 — 429 는 클라이언트가 재시도.
            let raw = try await client.holdings()
            let bp = try await client.buyingPower()
            let orders = try await client.openOrders()

            holdings = raw
                .filter { $0.marketCountry == "US" || $0.currency == "USD" }
                .map(Holding.init)
                .sorted {
                    let d = ($0.marketValue ?? 0) - ($1.marketValue ?? 0)
                    return d != 0 ? d > 0 : $0.symbol < $1.symbol
                }
            buyingPower = bp
            openOrders = orders.map(OpenOrder.init).sorted { ($0.orderedAt ?? .distantPast) > ($1.orderedAt ?? .distantPast) }
            errorMessage = nil
            lastUpdated = Date()
            onOpenOrders?(openOrders)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleHidden(_ symbol: String) {
        let s = symbol.uppercased()
        if hiddenSymbols.contains(s) { hiddenSymbols.remove(s) } else { hiddenSymbols.insert(s) }
    }

    func cancel(_ order: OpenOrder) async {
        guard let client else { return }
        cancellingOrderId = order.orderId
        defer { cancellingOrderId = nil }
        do {
            try await client.cancelOrder(order.orderId)
            await refresh()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
