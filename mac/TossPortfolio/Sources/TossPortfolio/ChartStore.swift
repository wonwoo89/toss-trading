import Foundation
import SwiftUI

@MainActor
final class ChartStore: ObservableObject {
    @Published var symbol = "" {
        didSet { if symbol != oldValue { strokes = DrawingStore.load(symbol) } }
    }
    @Published var interval: CandleInterval = .m5 { didSet { if interval != oldValue { recompute() } } }
    @Published var candles: [Candle] = [] { didSet { recompute() } }
    @Published var isLoading = false
    @Published var isLoadingOlder = false
    @Published var errorMessage: String?

    // 뷰포트: 화면에 보이는 봉 수, 마지막 봉 오른쪽의 빈 칸 수(음수면 과거로 스크롤됨).
    @Published var visibleBars: Double = 80
    @Published var rightMargin: Double = 6

    // 표시 옵션(영속) — 웹 ChartOptionsMenu. 볼린저·매물대는 기본 표시, 슈퍼트렌드는 기본 숨김.
    @Published var showBollinger: Bool = ChartStore.bool("chart.bollinger", true) { didSet { persist("chart.bollinger", showBollinger); recompute() } }
    @Published var showSupertrend: Bool = ChartStore.bool("chart.supertrend", false) { didSet { persist("chart.supertrend", showSupertrend); recompute() } }
    @Published var showVolumeProfile: Bool = ChartStore.bool("chart.volumeProfile", true) { didSet { persist("chart.volumeProfile", showVolumeProfile); recompute() } }
    @Published var vpMode: VolumeProfileMode = VolumeProfileMode(rawValue: UserDefaults.standard.string(forKey: "chart.vpMode") ?? "") ?? .total {
        didSet { UserDefaults.standard.set(vpMode.rawValue, forKey: "chart.vpMode") }
    }
    @Published var vpBins: Int = {
        let v = UserDefaults.standard.object(forKey: "chart.vpBins") as? Int ?? 30
        return min(120, max(5, v))
    }() { didSet { vpBins = min(120, max(5, vpBins)); UserDefaults.standard.set(vpBins, forKey: "chart.vpBins"); recompute() } }

    // 그리기(마우스 드래그로 자유선, 거의 수평이면 수평선으로 스냅) — 종목별 저장
    @Published var drawMode = false
    @Published var strokes: [DrawStroke] = []

    // 파생 데이터(캔들/옵션이 바뀔 때만 재계산)
    @Published private(set) var displayCandles: [Candle] = []
    @Published private(set) var bb: [BBPoint] = []
    @Published private(set) var st: [STPoint] = []
    @Published private(set) var vp: VolumeProfile?

    private static func bool(_ key: String, _ def: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? def }
    private func persist(_ key: String, _ v: Bool) { UserDefaults.standard.set(v, forKey: key) }

    /// 지표는 실제 캔들로, 화면은 분봉 공백을 채운 캔들로 그린다(표시 전용 — CandleChart.tsx fillCandleGaps).
    private func recompute() {
        displayCandles = Indicators.fillGaps(candles, intervalSec: interval.gapFillSeconds)
        bb = showBollinger ? Indicators.bollinger(candles) : []
        st = showSupertrend ? Indicators.supertrend(candles) : []
        vp = showVolumeProfile ? Indicators.volumeProfile(candles, bins: vpBins) : nil
    }

    func commitStroke(_ s: DrawStroke) { strokes.append(s); DrawingStore.save(symbol, strokes) }
    func undoStroke() { guard !strokes.isEmpty else { return }; strokes.removeLast(); DrawingStore.save(symbol, strokes) }
    func clearStrokes() { strokes = []; DrawingStore.save(symbol, strokes) }

    private var client: TossClient?
    private var nextBefore: String?
    private var generation = 0
    private var pollTask: Task<Void, Never>?

    init() {
        switch TossClient.shared {
        case .success(let c): client = c
        case .failure(let e): errorMessage = e.localizedDescription
        }
    }

    var hasMore: Bool { nextBefore != nil }

    // MARK: Load

    func open(_ symbol: String) {
        let s = symbol.trimmingCharacters(in: .whitespaces).uppercased()
        guard !s.isEmpty else { return }
        self.symbol = s
        UserDefaults.standard.set(s, forKey: "lastSymbol")   // 다음 실행 때 마지막 종목으로 시작
        Task { await reload() }
    }

    func setInterval(_ iv: CandleInterval) {
        guard iv != interval else { return }
        interval = iv
        Task { await reload() }
    }

    func reload() async {
        guard let client, !symbol.isEmpty else { return }
        generation += 1
        let gen = generation
        let sym = symbol, iv = interval
        candles = []
        nextBefore = nil
        errorMessage = nil
        isLoading = true
        visibleBars = 80
        rightMargin = 6
        defer { if gen == generation { isLoading = false } }
        do {
            let r = try await client.fetchCandles(symbol: sym, interval: iv, count: iv.defaultCount)
            guard gen == generation else { return }
            candles = r.candles
            nextBefore = r.nextBefore
            if r.candles.isEmpty { errorMessage = "\(sym) 캔들 데이터가 없습니다." }
        } catch {
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    func loadOlder() async {
        guard let client, let before = nextBefore, !isLoadingOlder, !isLoading else { return }
        let gen = generation
        let sym = symbol, iv = interval
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let r = try await client.fetchCandles(symbol: sym, interval: iv, count: iv.historyCount, before: before)
            guard gen == generation else { return }
            // 다음 커서가 그대로면(더 이상 과거 없음) 무한 요청 방지.
            nextBefore = (r.candles.isEmpty || r.nextBefore == before) ? nil : r.nextBefore
            candles = Self.merge(candles, r.candles)
        } catch {
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
        }
    }

    private static func merge(_ a: [Candle], _ b: [Candle]) -> [Candle] {
        var map: [Double: Candle] = [:]
        for c in a { map[c.t] = c }
        for c in b { map[c.t] = c }   // 뒤에 오는 쪽(새 데이터)이 우선
        return map.values.sorted { $0.t < $1.t }
    }

    // MARK: Live polling

    func startPolling() {
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let secs = self?.interval.pollSeconds ?? 5
                try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
                await self?.pollLatest()
            }
        }
    }

    func stopPolling() { pollTask?.cancel(); pollTask = nil }

    /// 주문 직후 등 즉시 최신 봉 반영.
    func refreshNow() async { await pollLatest() }

    private func pollLatest() async {
        guard let client, !symbol.isEmpty, !isLoading else { return }
        let gen = generation
        let sym = symbol, iv = interval
        guard let r = try? await client.fetchCandles(symbol: sym, interval: iv, count: 3), gen == generation else { return }
        candles = Self.merge(candles, r.candles)
    }

    // MARK: Viewport

    func pan(dx: CGFloat, barWidth: CGFloat) {
        guard barWidth > 0 else { return }
        rightMargin -= Double(dx / barWidth)
        clampViewport()
        if firstVisibleIndex < 15 { Task { await loadOlder() } }
    }

    func zoom(factor: CGFloat) {
        guard factor > 0 else { return }
        visibleBars = min(500, max(10, visibleBars / Double(factor)))
        clampViewport()
        if firstVisibleIndex < 15 { Task { await loadOlder() } }
    }

    var firstVisibleIndex: Double { Double(candles.count - 1) + rightMargin - visibleBars + 1 }

    private func clampViewport() {
        let upper = visibleBars * 0.4
        let lower = min(visibleBars * 0.3 - Double(candles.count - 1), upper)
        rightMargin = min(upper, max(lower, rightMargin))
    }
}
