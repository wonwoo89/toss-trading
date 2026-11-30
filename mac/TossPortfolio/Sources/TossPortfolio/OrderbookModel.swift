import Foundation
import SwiftUI

@MainActor
final class OrderbookModel: ObservableObject {
    @Published var symbol = ""
    @Published var bids: [BookLevel] = []
    @Published var asks: [BookLevel] = []
    @Published var trades: [TradeTick] = []
    @Published var isLoaded = false
    @Published var errorMessage: String?

    private var client: TossClient?
    private var pollTask: Task<Void, Never>?
    private var generation = 0

    init() { if case .success(let c) = TossClient.shared { client = c } }

    func setSymbol(_ s: String) {
        let sym = s.uppercased()
        guard sym != symbol else { return }
        symbol = sym
        generation += 1
        bids = []; asks = []; trades = []; isLoaded = false; errorMessage = nil
        if !sym.isEmpty { Task { await refresh() } }
    }

    /// 웹 MARKET_POLL_MS(500ms)와 동일 — 호가·체결 각 1콜씩 초당 4콜로 MARKET_DATA(10 TPS) 한도 안.
    func start() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                await self?.refresh()
            }
        }
    }
    func stop() { pollTask?.cancel(); pollTask = nil }

    func refresh() async {
        guard let client, !symbol.isEmpty else { return }
        let gen = generation, sym = symbol
        async let ob = try? client.orderbook(symbol: sym)
        async let tr = try? client.trades(symbol: sym)
        let (book, ticks) = await (ob, tr)
        guard gen == generation else { return }   // 종목이 바뀐 뒤 늦게 온 응답은 폐기
        // 일시 실패 시 직전 값을 유지(깜빡임 방지)
        if let book { bids = book.bids; asks = book.asks; isLoaded = true; errorMessage = nil }
        else if !isLoaded { errorMessage = "호가를 불러오지 못했습니다." }
        if let ticks { trades = ticks }
    }
}
