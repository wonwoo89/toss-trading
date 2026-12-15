import SwiftUI

// MARK: - 장 캘린더 (usMarketCalendar.ts)

struct SessionWindowRaw: Decodable { let startTime: String?; let endTime: String? }
struct MarketDayRaw: Decodable {
    let date: String?
    let dayMarket: SessionWindowRaw?
    let preMarket: SessionWindowRaw?
    let regularMarket: SessionWindowRaw?
    let afterMarket: SessionWindowRaw?
}
struct MarketCalendarRaw: Decodable {
    let today: MarketDayRaw?
    let previousBusinessDay: MarketDayRaw?
    let nextBusinessDay: MarketDayRaw?
}

enum SessionKind { case day, pre, regular, after, closed, holiday, unknown }

struct SessionStatus {
    var kind: SessionKind
    var label: String
    var detail: String?
    var countdown: String?
    var unavailable = false
}

enum MarketSession {
    private static let defs: [(SessionKind, String, KeyPath<MarketDayRaw, SessionWindowRaw?>)] = [
        (.day, "데이마켓", \.dayMarket), (.pre, "프리마켓", \.preMarket),
        (.regular, "정규장", \.regularMarket), (.after, "애프터마켓", \.afterMarket),
    ]

    private static func parse(_ w: SessionWindowRaw?) -> (Date, Date)? {
        guard let s = w?.startTime, let e = w?.endTime,
              let a = CandleTime.parse(s), let b = CandleTime.parse(e) else { return nil }
        return (Date(timeIntervalSince1970: a), Date(timeIntervalSince1970: b))
    }

    nonisolated(unsafe) private static let kstFormatter: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "HH:mm"; f.timeZone = TimeZone(identifier: "Asia/Seoul"); return f
    }()
    private static func kst(_ d: Date) -> String { kstFormatter.string(from: d) }

    static func countdown(_ ms: Double) -> String? {
        guard ms > 0 else { return nil }
        let total = Int((ms / 1000).rounded(.up))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    private static func collect(_ days: [MarketDayRaw?]) -> [(SessionKind, String, Date, Date)] {
        var out: [(SessionKind, String, Date, Date)] = []
        for case let day? in days { for (k, label, path) in defs { if let (s, e) = parse(day[keyPath: path]) { out.append((k, label, s, e)) } } }
        return out
    }

    /// 토스 캘린더는 세션을 KST 날짜로 버킷팅 — 정규장이 자정을 넘기므로 전날·오늘·다음날을 모두 모아 현재/다음 세션을 찾는다.
    /// 캘린더 문자열 파싱 결과 — 캘린더가 바뀔 때만 만들고, 1초 틱에서는 재사용한다.
    struct Prepared {
        let sessions: [(SessionKind, String, Date, Date)]
        let todayHasSessions: Bool
        let todayDate: String
        let valid: Bool
    }

    static func prepare(_ cal: MarketCalendarRaw?) -> Prepared {
        guard let today = cal?.today else { return Prepared(sessions: [], todayHasSessions: false, todayDate: "", valid: false) }
        return Prepared(sessions: collect([cal?.previousBusinessDay, today, cal?.nextBusinessDay]),
                        todayHasSessions: !collect([today]).isEmpty, todayDate: today.date ?? "", valid: true)
    }

    static func resolve(_ cal: MarketCalendarRaw?, now: Date = Date()) -> SessionStatus {
        resolve(prepare(cal), now: now)
    }

    static func resolve(_ p: Prepared, now: Date) -> SessionStatus {
        guard p.valid else { return SessionStatus(kind: .unknown, label: "장 정보 없음", unavailable: true) }
        let sessions = p.sessions

        for (k, label, s, e) in sessions where now >= s && now < e {
            return SessionStatus(kind: k, label: label, detail: "종료 \(kst(e)) KST", countdown: countdown(e.timeIntervalSince(now) * 1000))
        }
        if !p.todayHasSessions {
            return SessionStatus(kind: .holiday, label: "휴장", detail: "\(p.todayDate) 미국 휴장")
        }
        if let next = sessions.filter({ $0.2 > now }).min(by: { $0.2 < $1.2 }) {
            return SessionStatus(kind: .closed, label: "장 마감", detail: "\(next.1) \(kst(next.2)) KST", countdown: countdown(next.2.timeIntervalSince(now) * 1000))
        }
        return SessionStatus(kind: .closed, label: "장 마감", detail: "오늘 거래 종료")
    }
}

// MARK: - 지표 칩 (marketAnalytics.ts buildDayChangeMetric / buildDayPriceMetrics, commissionBreakEven.ts)

enum Bias { case bullish, bearish, neutral
    var color: Color { switch self { case .bullish: return Palette.up; case .bearish: return Palette.down; case .neutral: return .secondary } } }

struct Metric: Identifiable { let id: String; let label: String; let value: String; let bias: Bias }

enum MarketMetrics {
    private static func pct(_ v: Double) -> String { String(format: "%@%.2f%%", v > 0 ? "+" : "", v) }

    static func dayChange(prevClose: Double?, price: Double?) -> Metric {
        guard let pc = prevClose, pc > 0, let p = price else { return Metric(id: "day-change", label: "전일대비", value: "—", bias: .neutral) }
        let diff = p - pc, rate = diff / pc * 100
        // 토스 관례와 동일하게 금액 먼저, 등락률은 괄호 안에
        return Metric(id: "day-change", label: "전일대비", value: "\(Fmt.signedPrice(diff)) (\(Fmt.signedPercent(percent: rate, amount: diff)))",
                      bias: rate > 0 ? .bullish : rate < 0 ? .bearish : .neutral)
    }

    static func dayPrice(candles: [Candle], interval: CandleInterval, price: Double?) -> [Metric] {
        let empty = [Metric(id: "vwap", label: "VWAP", value: "—", bias: .neutral), Metric(id: "range", label: "당일 고저", value: "—", bias: .neutral)]
        guard let price, let d = Micro.daySummary(candles, interval: interval) else { return empty }
        let vwapDelta = d.vwap.flatMap { $0 > 0 ? (price - $0) / $0 * 100 : nil }
        let highDelta = d.high > 0 ? (price - d.high) / d.high * 100 : nil
        let lowDelta = d.low > 0 ? (price - d.low) / d.low * 100 : nil
        // 가격이 VWAP 위로 크게 벗어나면 과열(bearish), 아래면 저평가(bullish)
        let vwapBias: Bias = vwapDelta.map { $0 >= 0.5 ? .bearish : $0 <= -0.5 ? .bullish : .neutral } ?? .neutral
        var rangeBias = Bias.neutral
        if let h = highDelta, let l = lowDelta { rangeBias = abs(h) < abs(l) ? .bearish : abs(l) < abs(h) ? .bullish : .neutral }
        return [
            Metric(id: "vwap", label: "VWAP", value: vwapDelta.map { "\(pct($0)) (\(String(format: "%.2f", d.vwap!)))" } ?? "—", bias: vwapBias),
            Metric(id: "range", label: "당일 고저", value: (highDelta != nil && lowDelta != nil) ? "고 \(pct(highDelta!)) · 저 \(pct(lowDelta!))" : "—", bias: rangeBias),
        ]
    }
}

// MARK: - 모델 (장 캘린더 폴링 + 종목 경고)

@MainActor
final class MarketContextModel: ObservableObject {
    @Published var calendar: MarketCalendarRaw? { didSet { prepared = MarketSession.prepare(calendar) } }
    private(set) var prepared = MarketSession.prepare(nil)
    @Published var calendarError: String?
    @Published var warnings: [String] = []
    /// Nasdaq 거래정지 RSS — 종목별 최근 정지 1건(재개된 것 포함).
    @Published var halts: [String: TradeHalt] = [:]
    @Published var haltsUpdated: Date?

    private var client: TossClient?
    private var pollTask: Task<Void, Never>?
    private var warnSymbol = ""

    static let warningLabels = ["CAUTION": "투자유의", "WARNING": "투자경고", "RISK": "투자위험", "DELISTING": "상장폐지 예정",
                                "SUSPENDED": "거래정지", "HALTED": "거래중단", "HIGH_VOLATILITY": "변동성 주의", "LOW_LIQUIDITY": "유동성 주의"]

    init() { if case .success(let c) = TossClient.shared { client = c } }

    private var pollRefs = 0
    private var haltTask: Task<Void, Never>?
    func start() {
        pollRefs += 1
        if haltTask == nil {
            haltTask = Task { [weak self] in
                while !Task.isCancelled {
                    if let h = try? await TradeHalts.fetch() {
                        self?.halts = TradeHalts.latestBySymbol(h); self?.haltsUpdated = Date()
                    }
                    try? await Task.sleep(nanoseconds: 20_000_000_000)   // 피드는 분당 1회 갱신(max-age=55) — 20초 주기
                }
            }
        }
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.loadCalendar()
                try? await Task.sleep(nanoseconds: 60_000_000_000)   // 웹 MARKET_CALENDAR_POLL_MS
            }
        }
    }
    func stop() {
        pollRefs = max(0, pollRefs - 1)
        if pollRefs == 0 { pollTask?.cancel(); pollTask = nil; haltTask?.cancel(); haltTask = nil }
    }

    private func loadCalendar() async {
        guard let client else { return }
        do { calendar = try await client.usMarketCalendar(); calendarError = nil }
        catch { if calendar == nil { calendarError = error.localizedDescription } }
    }

    func loadWarnings(_ symbol: String) async {
        let s = symbol.uppercased()
        guard let client, !s.isEmpty, s != warnSymbol else { return }
        warnSymbol = s; warnings = []
        if let w = try? await client.warnings(symbol: s), warnSymbol == s { warnings = w }
    }
}

// MARK: - 화면 (ChartMarketContextPanel)

struct MarketContextView: View {
    @EnvironmentObject var ctx: MarketContextModel
    @EnvironmentObject var chart: ChartStore
    @EnvironmentObject var order: OrderModel
    @EnvironmentObject var portfolio: PortfolioStore

    var body: some View {
        // 1초 틱은 카운트다운이 있는 행(장 상태·거래정지)에만 — 지표 칩 등은 데이터가 바뀔 때만 다시 계산한다.
        content
        .onAppear { ctx.start() }
        .onDisappear { ctx.stop() }
        .task(id: chart.symbol) { await ctx.loadWarnings(chart.symbol) }
    }

    private var holding: Holding? { portfolio.holdings.first { $0.symbol.uppercased() == chart.symbol } }

    private var content: some View {
        let price = order.currentPrice ?? chart.candles.last?.c
        let commission = order.commissionPct
        let day = [MarketMetrics.dayChange(prevClose: order.previousClose, price: price)]
            + MarketMetrics.dayPrice(candles: chart.candles, interval: chart.interval, price: price)
        return VStack(alignment: .leading, spacing: 6) {
            TimelineView(.periodic(from: .now, by: 1)) { tl in
                let s = MarketSession.resolve(ctx.prepared, now: tl.date)
                let detail: String = s.unavailable
                    ? (ctx.calendarError ?? "장 정보 불러오는 중…")
                    : [s.detail, s.countdown.map { "남은 \($0)" }].compactMap { $0 }.joined(separator: " · ")
                row("장 상태") {
                    Text(s.label).font(.system(size: 12).weight(.semibold)).foregroundStyle(sessionColor(s.kind))
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            row("당일·변동") { chips(day) }
            if let h = holding, h.quantity > 0 { row("보유 포지션") { chips(position(h, price: price, commission: commission)) } }
            if let h = ctx.halts[chart.symbol.uppercased()], h.isActive || isToday(h.haltedAt) {
                TimelineView(.periodic(from: .now, by: h.isActive ? 1 : 3600)) { _ in
                    row("거래정지") {
                        Text(h.isActive ? "정지 중" : "재개됨")
                            .font(.system(size: 12).weight(.semibold)).foregroundStyle(h.isActive ? Palette.up : .secondary)
                        Text(haltDetail(h)).font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
            }
            if !ctx.warnings.isEmpty {
                row("종목 경고") {
                    Text(ctx.warnings.map { MarketContextModel.warningLabels[$0] ?? $0 }.joined(separator: " · "))
                        .font(.system(size: 12)).foregroundStyle(Palette.up)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func isToday(_ d: Date?) -> Bool {
        guard let d else { return false }
        return Date().timeIntervalSince(d) < 86_400
    }

    private static let kst: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "ko_KR")
        f.timeZone = TimeZone(identifier: "Asia/Seoul"); f.dateFormat = "MM.dd HH:mm:ss"
        return f
    }()

    private static func remaining(_ t: Date) -> String {
        let n = Int(t.timeIntervalSinceNow.rounded(.up))
        guard n > 0 else { return " · 재개 대기" }
        return String(format: " · 남은 %d:%02d", n / 60, n % 60)
    }

    private func haltDetail(_ h: TradeHalt) -> String {
        var parts = ["\(h.reasonLabel) (\(h.reasonCode))"]
        if let t = h.haltedAt { parts.append("정지 \(Self.kst.string(from: t)) KST") }
        if h.isActive {
            if let r = h.resumptionQuoteAt, r > (h.haltedAt ?? .distantPast) {
                parts.append("재개 예정 \(Self.kst.string(from: r)) KST" + Self.remaining(r))
            } else if h.isLULD, let t = h.haltedAt {
                // 피드는 정지 직후 재개 시각을 비워 둔다. LULD 정지는 5분이 기본이고, 재개 호가가 안 모이면 5분씩 연장된다.
                var r = t.addingTimeInterval(300)
                while r < Date() { r = r.addingTimeInterval(300) }
                parts.append("재개 예상 ~\(Self.kst.string(from: r)) KST" + Self.remaining(r) + " (5분 단위 연장 가능)")
            } else {
                parts.append("재개 시각 미정")
            }
        } else if let r = h.resumptionTradeAt {
            parts.append("재개 \(Self.kst.string(from: r)) KST")
        }
        parts.append("Nasdaq")
        return parts.joined(separator: " · ")
    }

    private func sessionColor(_ k: SessionKind) -> Color {
        switch k { case .day, .pre, .regular, .after: return .green; case .holiday: return .orange; default: return .secondary }
    }

    private func row<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary).frame(width: 64, alignment: .leading)
            FlowLayout(spacing: 8) { c() }
        }
    }

    private func chips(_ items: [Metric]) -> some View {
        ForEach(items) { m in
            HStack(spacing: 4) {
                Text(m.label).font(.system(size: 12)).foregroundStyle(.secondary)
                Text(m.value).font(.system(size: 12).weight(.semibold).monospacedDigit()).foregroundStyle(m.bias == .neutral ? Color.primary : m.bias.color)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Color.primary.opacity(0.06)))
        }
    }

    /// 평단 · 실수익률 · 손익분기 · 목표 도달 여부
    private func position(_ h: Holding, price: Double?, commission: Double?) -> [Metric] {
        var out: [Metric] = [Metric(id: "avg", label: "평단", value: Fmt.usd(h.averagePrice), bias: .neutral)]
        let rate = h.profitLossRate
        out.append(Metric(id: "pl", label: "실수익률", value: Fmt.signedPercent(rate: rate, amount: rate) ?? "—",
                          bias: (rate ?? 0) > 0 ? .bullish : (rate ?? 0) < 0 ? .bearish : .neutral))
        guard let avg = h.averagePrice, avg > 0 else { return out }

        let cp = commission ?? 0.015
        let be = TakeProfit.roundTripBreakEven(avg, commissionPct: cp)
        if let p = price, p > 0 {
            let dist = (be - p) / p * 100
            out.append(Metric(id: "be", label: "손익분기", value: dist <= 0 ? "도달 (\(Fmt.usd(be)))" : "+\(String(format: "%.2f", dist))% (\(Fmt.usd(be)))",
                              bias: dist <= 0 ? .bullish : .neutral))
        } else {
            out.append(Metric(id: "be", label: "손익분기", value: Fmt.usd(be), bias: .neutral))
        }

        // 목표 N%: 주문폼의 목표 수익률과 같은 값 — 수수료·세금 반영 목표가까지의 거리
        let target = Double(order.profitRateText).flatMap { $0 > 0 ? $0 : nil } ?? 3
        let tp = TakeProfit.sellPrice(avg: avg, qty: h.quantity, targetPct: target, cost: CostContext(h), commissionPct: commission)
        var label = "—", bias = Bias.neutral
        if let p = price, p > 0 {
            let d = (tp - p) / p * 100
            if d <= 0 { label = "목표 도달 (실수익 \(Tick.plain(target))%)"; bias = .bullish }
            else { label = "목표까지 +\(String(format: "%.2f", d))% (\(Fmt.usd(tp)))" }
        }
        out.append(Metric(id: "target", label: "목표 \(Tick.plain(target))%", value: label, bias: bias))
        return out
    }
}

/// 줄바꿈되는 가로 배치(칩 나열용).
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(proposal.width ?? .infinity, subviews).size
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let r = layout(bounds.width, subviews)
        for (i, p) in r.origins.enumerated() { subviews[i].place(at: CGPoint(x: bounds.minX + p.x, y: bounds.minY + p.y), proposal: .unspecified) }
    }
    private func layout(_ maxW: CGFloat, _ subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0, width: CGFloat = 0
        var origins: [CGPoint] = []
        for s in subviews {
            let sz = s.sizeThatFits(.unspecified)
            if x > 0, x + sz.width > maxW { x = 0; y += rowH + spacing; rowH = 0 }
            origins.append(CGPoint(x: x, y: y))
            x += sz.width + spacing; rowH = max(rowH, sz.height); width = max(width, x - spacing)
        }
        return (CGSize(width: width, height: y + rowH), origins)
    }
}
