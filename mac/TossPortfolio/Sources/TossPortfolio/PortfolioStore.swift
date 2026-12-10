import Foundation
import SwiftUI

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

    private static let hiddenKey = "hiddenSymbols"
    /// 미체결 목록이 갱신될 때마다 호출 — 접수/체결/취소 알림 감지용.
    var onOpenOrders: (([OpenOrder]) -> Void)?
    private var client: TossClient?
    private var pollTask: Task<Void, Never>?

    init() {
        hiddenSymbols = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? [])
        switch TossClient.shared {
        case .success(let c): client = c
        case .failure(let e): errorMessage = e.localizedDescription
        }
        NotificationCenter.default.addObserver(forName: PollKick.name, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.restart() }
        }
    }

    // MARK: Derived (useSymbolTrading.portfolioTotals 와 동일 규칙)

    var visibleHoldings: [Holding] { holdings.filter { !hiddenSymbols.contains($0.symbol.uppercased()) } }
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
