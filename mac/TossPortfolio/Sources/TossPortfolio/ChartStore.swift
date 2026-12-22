import Foundation
import SwiftUI
import AppKit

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
    @Published var visibleBars: Double = 80 { didSet { scheduleViewportSave() } }
    @Published var rightMargin: Double = 6 { didSet { scheduleViewportSave() } }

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

    private static func bool(_ key: String, _ def: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? def }
    private func persist(_ key: String, _ v: Bool) { UserDefaults.standard.set(v, forKey: key) }

    /// 지표는 실제 캔들로, 화면은 분봉 공백을 채운 캔들로 그린다(표시 전용 — CandleChart.tsx fillCandleGaps).
    private func recompute() {
        let oldLastT = displayCandles.last?.t
        displayCandles = Indicators.fillGaps(candles, intervalSec: interval.gapFillSeconds)
        keepViewportAnchored(previousLastTime: oldLastT)
        bb = showBollinger ? Indicators.bollinger(candles) : []
        st = showSupertrend ? Indicators.supertrend(candles) : []
    }

    func commitStroke(_ s: DrawStroke) { strokes.append(s); DrawingStore.save(symbol, strokes) }
    func undoStroke() { guard !strokes.isEmpty else { return }; strokes.removeLast(); DrawingStore.save(symbol, strokes) }
    func clearStrokes() { strokes = []; DrawingStore.save(symbol, strokes) }

    private var client: TossClient?
    private var nextBefore: String?
    private var generation = 0
    private var pollTask: Task<Void, Never>?

    init() {
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.flushViewportSave() }
        }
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
        flushViewportSave()          // 떠나는 종목/봉의 보기 상태를 먼저 저장
        viewportReady = false        // 새 뷰포트가 정해질 때까지 저장 금지
        defer { if gen == generation { isLoading = false } }
        do {
            let r = try await client.fetchCandles(symbol: sym, interval: iv, count: iv.defaultCount)
            guard gen == generation else { return }
            candles = r.candles
            applyInitialViewport()
            nextBefore = r.nextBefore
            lastUpdate = Date(); pollError = nil
            if r.candles.isEmpty { errorMessage = "\(sym) 캔들 데이터가 없습니다." }
        } catch {
            guard gen == generation else { return }
            errorMessage = error.localizedDescription
            applyInitialViewport()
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
        // 빠른 경로: 새 봉이 전부 기존 마지막 봉 이후(실시간 폴링)면 꼬리만 교체 — 전체 사전·정렬을 피한다.
        let newer = b.sorted { $0.t < $1.t }
        if let lastT = a.last?.t, let firstNew = newer.first?.t, firstNew >= lastT || a.isEmpty {
            var out = a
            while let l = out.last, l.t >= firstNew { out.removeLast() }
            out.append(contentsOf: newer)
            return out
        }
        if a.isEmpty { return newer }
        var map: [Double: Candle] = [:]
        for c in a { map[c.t] = c }
        for c in b { map[c.t] = c }   // 뒤에 오는 쪽(새 데이터)이 우선
        return map.values.sorted { $0.t < $1.t }
    }

    // MARK: Live polling

    // 시작/중지는 참조 카운트로 — 레이아웃 전환 중 '새 화면 appear → 옛 화면 disappear' 순서가 되어도 폴링이 꺼지지 않게 한다.
    private var pollRefs = 0
    private var kickObserver: NSObjectProtocol?

    func startPolling() {
        pollRefs += 1
        if kickObserver == nil {
            kickObserver = NotificationCenter.default.addObserver(forName: PollKick.name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.restartPolling() }
            }
        }
        launchPollTask()
    }

    func stopPolling() {
        pollRefs = max(0, pollRefs - 1)
        if pollRefs == 0 { pollTask?.cancel(); pollTask = nil }
    }

    /// 활성화/잠자기 해제 시: 멈춰 있을 수 있는 체인을 끊고 다시 시작.
    private func restartPolling() {
        guard pollRefs > 0 else { return }
        pollTask?.cancel(); pollTask = nil
        launchPollTask()
    }

    private func launchPollTask() {
        guard pollTask == nil, pollRefs > 0 else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                let secs = self?.interval.pollSeconds ?? 0.5
                try? await Task.sleep(nanoseconds: UInt64(secs * 1_000_000_000))
                await self?.pollLatest()
            }
        }
    }

    /// 주문 직후 등 즉시 최신 봉 반영.
    func refreshNow() async { await pollLatest() }

    /// 마지막으로 서버에서 최신 봉을 받은 시각 / 직전 폴링 실패 사유 — 화면에 지연·실패를 드러내는 데 쓴다.
    @Published private(set) var lastUpdate: Date?
    @Published private(set) var pollError: String?

    private func pollLatest() async {
        guard let client, !symbol.isEmpty, !isLoading else { return }
        let gen = generation
        let sym = symbol, iv = interval
        do {
            let r = try await client.fetchCandles(symbol: sym, interval: iv, count: 3, timeout: TossClient.pollTimeout)
            guard gen == generation else { return }
            // 바뀐 게 없으면 대입하지 않는다 — @Published 발행·지표 재계산·화면 갱신을 모두 건너뛴다.
            let merged = Self.merge(candles, r.candles)
            if merged != candles { candles = merged }
            // 갱신 시각은 2초 이상 지났을 때만 발행(지연 판정 기준은 5초) — 폴링마다 전체 화면이 다시 그려지는 것을 막는다.
            let now = Date()
            if lastUpdate.map({ now.timeIntervalSince($0) >= 2 }) ?? true { lastUpdate = now }
            if pollError != nil { pollError = nil }
        } catch {
            guard gen == generation else { return }
            let msg = error.localizedDescription
            if pollError != msg { pollError = msg }   // 조용히 삼키지 않는다 — 헤더에 표시
        }
    }

    // MARK: Viewport 저장·복원 (웹 chartViewportPreference — 종목:봉 단위별로 줌·스크롤 위치 기억)

    private struct SavedViewport: Codable { var visibleBars: Double; var rightMargin: Double }
    private var viewportReady = false
    /// 초기 보기를 적용한 직후의 visibleBars — 이 값에서 벗어났을 때(=사용자가 줌했을 때)만 공유 줌으로 저장한다.
    private var appliedBars = 0.0
    private var viewportKey: String?
    private var saveTask: Task<Void, Never>?

    private func viewportStorageKey(_ k: String) -> String { "viewport.\(k)" }
    /// 종목·봉 단위와 무관하게 공유하는 마지막 확대 수치(웹 chart-bar-spacing). 사용자가 직접 줌/팬한 뒤에만 갱신된다.
    private static let sharedBarsKey = "viewport.sharedVisibleBars"
    private static func loadSharedBars() -> Double? {
        let v = UserDefaults.standard.double(forKey: sharedBarsKey)
        return v.isFinite && v >= 10 && v <= 500 ? v : nil
    }

    /// 저장해도/복원해도 안전한 값인지 — 비정상 스냅샷이 복원돼 차트가 깨지는 것을 막는다.
    private func isUsable(_ v: SavedViewport) -> Bool {
        guard v.visibleBars.isFinite, v.rightMargin.isFinite else { return false }
        guard v.visibleBars >= 10, v.visibleBars <= 500 else { return false }
        return v.rightMargin >= -(Double(displayCandles.count) + 120) && v.rightMargin <= v.visibleBars * 2
    }

    /// 실시간 근처 판정 — 마지막 봉이 오른쪽 경계 근처(여백 -2 ~ 화면의 50%)에 있을 때 (웹 isNearRealtimeViewport).
    static func isNearRealtime(rightMargin: Double, visibleBars: Double) -> Bool {
        rightMargin >= -2 && rightMargin <= visibleBars * Self.rightMarginFraction * 1.5
    }
    /// 실시간 뷰의 오른쪽 여백 비율(웹 RIGHT_MARGIN_FRACTION = 1/3).
    static let rightMarginFraction = 1.0 / 3.0

    /// 데이터가 정해진 뒤 한 번 호출.
    /// - 저장된 보기 상태가 있으면 복원(실시간 근처였다면 오른쪽 여백은 1/3 로 다시 맞춘다).
    /// - 없으면 불러온 봉 전체가 한 화면에 들어오게 맞추고(fit) 오른쪽에 화면 폭의 1/3 여백을 둔다.
    func applyInitialViewport() {
        let key = "\(symbol):\(interval.rawValue)"
        viewportKey = key
        var bars = 80.0, margin = 6.0
        if let shared = Self.loadSharedBars() {
            // 종목을 바꿔도 방금 보던 확대 수치를 유지하고, 항상 최신 봉(오른쪽 1/3 여백) 위치로 연다.
            // 봉이 화면보다 적어도 마지막 봉은 같은 위치에 놓여 차트가 한쪽으로 벗어나지 않는다.
            bars = shared
            margin = bars * Self.rightMarginFraction
        } else if let d = UserDefaults.standard.data(forKey: viewportStorageKey(key)),
           let saved = try? JSONDecoder().decode(SavedViewport.self, from: d), isUsable(saved) {
            bars = saved.visibleBars
            margin = Self.isNearRealtime(rightMargin: saved.rightMargin, visibleBars: bars)
                ? bars * Self.rightMarginFraction : saved.rightMargin
        } else if displayCandles.count >= 2 {
            // 봉 n개가 화면의 2/3 를 차지하고 오른쪽 1/3 이 여백이 되도록: 보이는 칸 = n × 1.5
            bars = min(500, max(10, Double(displayCandles.count) * 1.5))
            margin = bars * Self.rightMarginFraction
        }
        visibleBars = bars
        rightMargin = margin
        clampViewport()
        appliedBars = visibleBars
        viewportReady = true
    }

    /// 팬/줌 중 잦은 쓰기를 피하려고 잠깐 모았다가 저장.
    private func scheduleViewportSave() {
        guard viewportReady else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { self?.flushViewportSave() }
        }
    }

    func flushViewportSave() {
        saveTask?.cancel(); saveTask = nil
        guard viewportReady, let key = viewportKey else { return }
        let v = SavedViewport(visibleBars: visibleBars, rightMargin: rightMargin)
        guard isUsable(v), let d = try? JSONEncoder().encode(v) else { return }
        UserDefaults.standard.set(d, forKey: viewportStorageKey(key))
        if abs(v.visibleBars - appliedBars) > 0.01,
           UserDefaults.standard.double(forKey: Self.sharedBarsKey) != v.visibleBars {
            UserDefaults.standard.set(v.visibleBars, forKey: Self.sharedBarsKey)
        }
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

    /// 화면(ChartGeometry)이 쓰는 표시용 캔들 기준 — 공백 채움 캔들이 섞여도 같은 좌표계로 계산한다.
    var firstVisibleIndex: Double { Double(displayCandles.count - 1) + rightMargin - visibleBars + 1 }

    private func clampViewport() {
        let upper = visibleBars * 0.4
        let lower = min(visibleBars * 0.3 - Double(displayCandles.count - 1), upper)
        rightMargin = min(upper, max(lower, rightMargin))
    }

    /// 끝에 새 봉이 붙었을 때 보기를 어떻게 할지 (웹 isNearRealtimeViewport / enforceRealtimeRightMargin).
    /// - 실시간 근처: 오른쪽 여백을 1/3 로 유지 — 화면이 새 봉을 따라간다.
    /// - 과거를 보는 중: 같은 시간대를 유지하려고 여백을 새 봉 수만큼 줄인다(안 그러면 봉이 생길 때마다 화면이 한 칸씩 밀림).
    /// 과거 봉을 앞에 붙이는 경우(loadOlder)는 여백이 '마지막 봉 기준'이라 영향이 없다.
    private func keepViewportAnchored(previousLastTime: Double?) {
        guard viewportReady, let previousLastTime else { return }
        let appended = displayCandles.reversed().prefix(while: { $0.t > previousLastTime }).count
        guard appended > 0 else { return }
        if Self.isNearRealtime(rightMargin: rightMargin, visibleBars: visibleBars) {
            rightMargin = visibleBars * Self.rightMarginFraction
        } else {
            rightMargin -= Double(appended)
        }
    }
}
