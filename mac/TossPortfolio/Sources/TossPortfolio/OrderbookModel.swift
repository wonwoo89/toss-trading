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

    // 시작/중지는 참조 카운트 — 레이아웃 전환 중 appear/disappear 순서가 뒤바뀌어도 폴링이 꺼지지 않게.
    private var pollRefs = 0
    private var kickObserver: NSObjectProtocol?

    /// 웹 MARKET_POLL_MS(500ms)와 동일 — 호가·체결 각 1콜씩 초당 4콜로 MARKET_DATA(10 TPS) 한도 안.
    func start() {
        pollRefs += 1
        if kickObserver == nil {
            kickObserver = NotificationCenter.default.addObserver(forName: PollKick.name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.restart() }
            }
        }
        launch()
    }

    func stop() {
        pollRefs = max(0, pollRefs - 1)
        if pollRefs == 0 { pollTask?.cancel(); pollTask = nil }
    }

    private func restart() {
        guard pollRefs > 0 else { return }
        pollTask?.cancel(); pollTask = nil
        launch()
    }

    private func launch() {
        guard pollTask == nil, pollRefs > 0 else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                await self?.refresh()
            }
        }
    }

    func refresh() async {
        guard let client, !symbol.isEmpty else { return }
        let gen = generation, sym = symbol
        async let ob = try? client.orderbook(symbol: sym)
        async let tr = try? client.trades(symbol: sym)
        let (book, ticks) = await (ob, tr)
        guard gen == generation else { return }   // 종목이 바뀐 뒤 늦게 온 응답은 폐기
        // 일시 실패 시 직전 값을 유지(깜빡임 방지)
        if let book {
            // 값이 같으면 대입하지 않는다(0.5초 폴링마다 호가·주문폼 화면이 다시 그려지지 않게)
            if bids != book.bids { bids = book.bids }
            if asks != book.asks { asks = book.asks }
            if !isLoaded { isLoaded = true }
            if errorMessage != nil { errorMessage = nil }
        }
        else if !isLoaded { errorMessage = "호가를 불러오지 못했습니다." }
        if let ticks, ticks != trades { trades = ticks }
    }
}
