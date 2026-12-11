import SwiftUI
import AppKit

// MARK: - 입력(호버·드래그·스크롤·핀치) — SwiftUI 에 없는 휠/핀치를 NSView 로 받는다.

struct ChartInput: NSViewRepresentable {
    var onHover: (CGPoint?) -> Void
    /// 마우스 다운 — true 를 돌려주면 이후 드래그를 소유자가 처리(주문선 드래그·그리기), false 면 차트 이동(팬).
    var onDown: (CGPoint) -> Bool
    var onDrag: (CGPoint) -> Void
    var onUp: (CGPoint) -> Void
    var onPan: (CGFloat) -> Void
    var onZoom: (CGFloat) -> Void
    var crosshairCursor = false

    func makeNSView(context: Context) -> InputView { let v = InputView(); v.owner = self; return v }
    func updateNSView(_ v: InputView, context: Context) { v.owner = self; v.window?.invalidateCursorRects(for: v) }

    final class InputView: NSView {
        var owner: ChartInput?
        private var captured = false
        override var isFlipped: Bool { true }
        override var acceptsFirstResponder: Bool { true }

        override func resetCursorRects() {
            if owner?.crosshairCursor == true { addCursorRect(bounds, cursor: .crosshair) }
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero,
                options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                owner: self, userInfo: nil))
        }
        private func point(_ e: NSEvent) -> CGPoint { convert(e.locationInWindow, from: nil) }

        override func mouseMoved(with e: NSEvent) { owner?.onHover(point(e)) }
        override func mouseExited(with e: NSEvent) { owner?.onHover(nil) }
        override func mouseDown(with e: NSEvent) { captured = owner?.onDown(point(e)) ?? false }
        override func mouseDragged(with e: NSEvent) {
            owner?.onHover(point(e))
            if captured { owner?.onDrag(point(e)) } else { owner?.onPan(e.deltaX) }
        }
        override func mouseUp(with e: NSEvent) {
            if captured { owner?.onUp(point(e)) }
            captured = false
        }
        override func scrollWheel(with e: NSEvent) {
            let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
            if abs(dx) > abs(dy) { owner?.onPan(dx) }
            else { owner?.onZoom(CGFloat(exp(Double(dy) * (e.hasPreciseScrollingDeltas ? 0.01 : 0.05)))) }
        }
        override func magnify(with e: NSEvent) { owner?.onZoom(1 + e.magnification) }
    }
}

/// 오프스크린 렌더링(검증) 중에는 NSView 입력 오버레이를 건너뛴다 — ImageRenderer 가 NSViewRepresentable 을 못 그림.
enum RenderMode { nonisolated(unsafe) static var offscreen = false }

/// 차트에 점선으로 그리는 미체결 지정가 주문(현재 종목만).
struct ChartOrderLine: Equatable, Identifiable {
    let id: String          // orderId
    let isBuy: Bool
    let price: Double
    let quantity: Double?
}

// MARK: - 좌표계 (그리기·드래그 입력과 렌더링이 같은 변환을 쓰도록 한 곳에)

struct ChartGeometry {
    static let axisW: CGFloat = 76, timeH: CGFloat = 26, topPad: CGFloat = 30

    let size: CGSize
    let candles: [Candle]
    let visibleBars: Double
    let rightMargin: Double
    let plotW: CGFloat, priceH: CGFloat, volTop: CGFloat, volH: CGFloat, barW: CGFloat
    let leftSlot: Double, rightEdge: Double
    let pMin: Double, pMax: Double, vMax: Double
    let lo: Int, hi: Int   // 그릴 캔들 인덱스 범위(양옆 1칸 여유 포함)

    /// 화면에 실제로 보이는 캔들 구간(웹 visibleLogicalRange 의 ceil(from)…floor(to)). 최고/최저 마커·매물대 계산 기준.
    var visibleIndexRange: ClosedRange<Int>? {
        let from = max(0, Int(leftSlot.rounded(.up))), to = min(candles.count - 1, Int(rightEdge.rounded(.down)))
        return from <= to ? from...to : nil
    }

    @MainActor init(size: CGSize, store: ChartStore) {
        self.size = size
        candles = store.displayCandles
        visibleBars = store.visibleBars; rightMargin = store.rightMargin
        plotW = size.width - Self.axisW
        let bodyH = size.height - Self.timeH - Self.topPad
        priceH = bodyH * 0.78
        volTop = Self.topPad + priceH + 8
        volH = size.height - Self.timeH - volTop
        barW = max(1, plotW / CGFloat(store.visibleBars))
        rightEdge = Double(candles.count - 1) + store.rightMargin
        leftSlot = rightEdge - store.visibleBars + 1

        lo = max(0, Int(leftSlot.rounded(.down)) - 1)
        hi = min(candles.count - 1, Int(rightEdge.rounded(.up)) + 1)
        if candles.isEmpty || lo > hi { pMin = 0; pMax = 1; vMax = 1; return }
        let vis = candles[lo...hi]
        var mn = vis.map(\.l).min()!, mx = vis.map(\.h).max()!
        // 오토스케일에 켜진 지표(볼린저·슈퍼트렌드)도 포함 — 밴드가 잘리지 않게
        let t0 = vis.first!.t, t1 = vis.last!.t
        for p in store.bb where p.t >= t0 && p.t <= t1 { mn = min(mn, p.lower); mx = max(mx, p.upper) }
        for p in store.st where p.t >= t0 && p.t <= t1 { mn = min(mn, p.value); mx = max(mx, p.value) }
        if mx - mn < 1e-9 { mx += 0.5; mn -= 0.5 }
        // 상단은 넉넉히(15%) — 가격이 최고점 부근일 때 캔들이 위에 붙지 않도록. 하단은 6%.
        let range = mx - mn
        pMin = mn - range * 0.06; pMax = mx + range * 0.15
        vMax = max(vis.map(\.v).max() ?? 1, 1)
    }

    func x(_ i: Double) -> CGFloat { CGFloat(i - leftSlot + 0.5) * barW }
    func index(atX px: CGFloat) -> Double { Double(px / barW) + leftSlot - 0.5 }
    func y(_ p: Double) -> CGFloat { Self.topPad + CGFloat((pMax - p) / (pMax - pMin)) * priceH }
    func price(atY py: CGFloat) -> Double { pMax - Double((py - Self.topPad) / priceH) * (pMax - pMin) }

    // 시간 ↔ 분수 인덱스 — 마지막 캔들 뒤(미래)·첫 캔들 앞은 봉 길이로 외삽
    func index(forTime t: Double, step: Double) -> Double {
        guard let first = candles.first, let last = candles.last else { return 0 }
        if t >= last.t { return Double(candles.count - 1) + (t - last.t) / step }
        if t <= first.t { return (t - first.t) / step }
        var l = 0, r = candles.count - 1
        while r - l > 1 { let m = (l + r) / 2; if candles[m].t <= t { l = m } else { r = m } }
        let a = candles[l].t, b = candles[r].t
        return Double(l) + (b > a ? (t - a) / (b - a) : 0)
    }
    func time(atIndex idx: Double, step: Double) -> Double {
        guard let first = candles.first, let last = candles.last else { return 0 }
        let i = Int(idx.rounded())
        if i >= 0 && i < candles.count { return candles[i].t }
        return i >= candles.count ? last.t + Double(i - (candles.count - 1)) * step : first.t + Double(i) * step
    }
}

// MARK: - 차트

struct CandleChartView: View {
    @ObservedObject var store: ChartStore
    var averagePrice: Double?
    var orderLines: [ChartOrderLine] = []
    /// 주문선을 끌어 놓았을 때(의미 있는 이동) — 정정 확인을 요청.
    var onReviseRequest: ((ChartOrderLine, Double) -> Void)?
    /// 그리기 모드에서 짧게 탭한 가격 → 주문폼 지정가로.
    var onPickPrice: ((Double) -> Void)?
    var interactive = true

    @State private var hover: CGPoint?
    @State private var dragLine: Int?
    @State private var dragPrice: Double?
    @State private var session: DrawSession?
    @State private var active: DrawStroke?

    private struct DrawSession {
        var startX: CGFloat, startY: CGFloat, startPrice: Double
        var minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat
        var lastPrice: Double
        var startedAt = Date()
        var points: [DrawPoint] = []
    }

    private let blue = Color(red: 0x31 / 255, green: 0x82 / 255, blue: 0xF6 / 255)
    private let bbColor = Color(red: 0xF5 / 255, green: 0xD5 / 255, blue: 0x47 / 255)

    var body: some View {
        GeometryReader { geo in
            let g = ChartGeometry(size: geo.size, store: store)
            ZStack {
                if RenderMode.offscreen {
                    Canvas { ctx, size in draw(ctx, g, now: Date()) }
                } else {
                    // 본 캔버스는 데이터·뷰포트가 바뀔 때만 다시 그린다. 1초 카운트다운은 작은 오버레이만 갱신.
                    Canvas { ctx, size in draw(ctx, g, now: nil) }
                    TimelineView(.periodic(from: .now, by: 1)) { tl in
                        Canvas { ctx, size in drawCountdown(ctx, g, now: tl.date) }
                    }
                    .allowsHitTesting(false)
                }
                if interactive && !RenderMode.offscreen {
                    ChartInput(
                        onHover: { hover = $0 },
                        onDown: { down($0, g) },
                        onDrag: { drag($0, g) },
                        onUp: { up($0, g) },
                        onPan: { store.pan(dx: $0, barWidth: g.barW) },
                        onZoom: { store.zoom(factor: $0) },
                        crosshairCursor: store.drawMode
                    )
                }
            }
        }
    }

    // MARK: 입력 처리

    private var step: Double { store.interval.seconds }

    private func down(_ p: CGPoint, _ g: ChartGeometry) -> Bool {
        guard !g.candles.isEmpty, p.x <= g.plotW, p.y >= ChartGeometry.topPad, p.y <= ChartGeometry.topPad + g.priceH else { return false }
        let price = g.price(atY: p.y)
        if store.drawMode {
            let t = g.time(atIndex: g.index(atX: p.x), step: step)
            session = DrawSession(startX: p.x, startY: p.y, startPrice: price, minX: p.x, maxX: p.x, minY: p.y, maxY: p.y,
                                  lastPrice: price, points: [DrawPoint(t: t, price: price)])
            active = DrawStroke(kind: .free, price: price, points: session!.points)
            return true
        }
        // 미체결 주문선 근처(±8pt)면 드래그 정정 모드
        for (i, l) in orderLines.enumerated() where abs(g.y(l.price) - p.y) <= 8 {
            dragLine = i; dragPrice = price
            return true
        }
        return false
    }

    private func drag(_ p: CGPoint, _ g: ChartGeometry) {
        let price = g.price(atY: min(max(p.y, ChartGeometry.topPad), ChartGeometry.topPad + g.priceH))
        if dragLine != nil { dragPrice = price; return }
        guard var s = session else { return }
        s.minX = min(s.minX, p.x); s.maxX = max(s.maxX, p.x); s.minY = min(s.minY, p.y); s.maxY = max(s.maxY, p.y)
        s.lastPrice = price
        s.points.append(DrawPoint(t: g.time(atIndex: g.index(atX: p.x), step: step), price: price))
        session = s
        active = DrawStroke(kind: .free, price: s.startPrice, points: s.points)
    }

    private func up(_ p: CGPoint, _ g: ChartGeometry) {
        defer { dragLine = nil; dragPrice = nil; session = nil; active = nil }
        if let i = dragLine, i < orderLines.count, let np = dragPrice {
            let line = orderLines[i]
            let revised = Tick.floor(np)
            let moved = abs(g.y(line.price) - p.y)
            // 의미 있는 이동만 정정(8pt 이상 + 가격 0.05% 이상)
            if moved >= 8, revised > 0, abs(revised - line.price) / line.price > 0.0005 { onReviseRequest?(line, revised) }
            return
        }
        guard let s = session else { return }
        let moved = max(s.maxX - s.minX, s.maxY - s.minY)
        // 짧은 탭 → 지정가 입력
        if Date().timeIntervalSince(s.startedAt) < 0.35, moved < 7 { onPickPrice?(s.startPrice); return }
        // 거의 수평(세로 10pt 미만·가로 40pt 이상) → 수평선으로 스냅
        if s.maxY - s.minY < 10, s.maxX - s.minX > 40 {
            store.commitStroke(DrawStroke(kind: .hline, price: (s.startPrice + s.lastPrice) / 2, points: []))
            return
        }
        if s.points.count >= 2 { store.commitStroke(DrawStroke(kind: .free, price: s.startPrice, points: s.points)) }
    }

    // MARK: 그리기

    private func draw(_ ctx: GraphicsContext, _ g: ChartGeometry, now: Date?) {
        let size = g.size
        let candles = g.candles
        let up = Palette.up, down = Palette.down
        let grid = Color.primary.opacity(0.07), dim = Color.secondary
        let axisW = ChartGeometry.axisW, timeH = ChartGeometry.timeH, topPad = ChartGeometry.topPad
        guard !candles.isEmpty, g.lo <= g.hi else { return }
        let plotW = g.plotW, barW = g.barW

        // 가격 격자 + 우측 축
        for tick in niceTicks(g.pMin, g.pMax, target: 6) {
            let ty = g.y(tick)
            guard ty > topPad, ty < topPad + g.priceH else { continue }
            hLine(ctx, y: ty, width: plotW, color: grid, dash: [])
            ctx.draw(Text(Fmt.price(tick)).font(.system(size: 12).monospacedDigit()).foregroundColor(dim), at: CGPoint(x: plotW + 6, y: ty), anchor: .leading)
        }

        // 시간 축
        var lastDay = -1
        let stepBars = max(1, Int((130 / barW).rounded()))
        let cal = Calendar.current
        var i = (Int(g.leftSlot.rounded(.up)) / stepBars) * stepBars
        while Double(i) <= g.rightEdge {
            if i >= 0, i < candles.count {
                let px = g.x(Double(i))
                if px > 20, px < plotW - 20 {
                    var line = Path(); line.move(to: CGPoint(x: px, y: topPad)); line.addLine(to: CGPoint(x: px, y: topPad + g.priceH))
                    ctx.stroke(line, with: .color(grid), lineWidth: 1)
                    let d = Date(timeIntervalSince1970: candles[i].t)
                    let day = cal.ordinality(of: .day, in: .era, for: d) ?? 0
                    ctx.draw(Text(timeLabel(d, newDay: day != lastDay)).font(.system(size: 12)).foregroundColor(dim), at: CGPoint(x: px, y: size.height - timeH / 2), anchor: .center)
                    lastDay = day
                }
            }
            i += stepBars
        }

        // 매물대 — 캔들 뒤(좌측)에 가격대별 누적 거래량 가로 바. 폭·투명도는 거래량 비중에 비례.
        // 현재 보이는 캔들만으로 계산 — 이동·확대를 따라간다(웹 scheduleHighLowMarkersUpdate)
        if store.showVolumeProfile, let r = g.visibleIndexRange,
           let vp = Indicators.volumeProfile(Array(candles[r]), bins: store.vpBins) {
            let maxW = plotW * 0.5
            for b in vp.bins {
                let total = b.up + b.down
                guard total > 0 else { continue }
                let yT = min(g.y(b.high), g.y(b.low)), yB = max(g.y(b.high), g.y(b.low))
                guard yB > topPad, yT < topPad + g.priceH else { continue }
                let h = max(1, yB - yT - 1)
                let ratio = total / vp.maxTotal
                let alpha = 0.25 + (0.8 - 0.25) * ratio
                if store.vpMode == .updown {
                    let uw = b.up / vp.maxTotal * maxW, dw = b.down / vp.maxTotal * maxW
                    if uw > 0 { ctx.fill(Path(CGRect(x: 0, y: yT, width: uw, height: h)), with: .color(Color(red: 0xF0 / 255, green: 0x44 / 255, blue: 0x52 / 255).opacity(alpha))) }
                    if dw > 0 { ctx.fill(Path(CGRect(x: uw, y: yT, width: dw, height: h)), with: .color(blue.opacity(alpha))) }
                } else {
                    ctx.fill(Path(CGRect(x: 0, y: yT, width: ratio * maxW, height: h)), with: .color(blue.opacity(alpha)))
                }
            }
        }

        // 시간 → 표시 인덱스(공백 채움 캔들 기준)
        // 매 프레임 전체 사전을 만들지 않도록 — 볼린저/슈퍼트렌드를 그릴 때만 처음 한 번 만든다.
        var idxCache: [Double: Int]?
        func px(_ t: Double) -> CGFloat? {
            if idxCache == nil { idxCache = Dictionary(candles.enumerated().map { ($1.t, $0) }, uniquingKeysWith: { a, _ in a }) }
            return idxCache![t].map { g.x(Double($0)) }
        }

        // 볼린저밴드: 채움 + 상·하단(점선)·중간(실선)
        if store.showBollinger, store.bb.count >= 2 {
            let pts = store.bb.compactMap { p -> (CGFloat, BBPoint)? in px(p.t).map { ($0, p) } }.filter { $0.0 > -barW && $0.0 < plotW + barW }
            if pts.count >= 2 {
                var fill = Path()
                fill.move(to: CGPoint(x: pts[0].0, y: g.y(pts[0].1.upper)))
                for (x, p) in pts.dropFirst() { fill.addLine(to: CGPoint(x: x, y: g.y(p.upper))) }
                for (x, p) in pts.reversed() { fill.addLine(to: CGPoint(x: x, y: g.y(p.lower))) }
                fill.closeSubpath()
                ctx.fill(fill, with: .color(bbColor.opacity(0.08)))
                func line(_ v: KeyPath<BBPoint, Double>, dash: [CGFloat]) {
                    var path = Path()
                    for (k, (x, p)) in pts.enumerated() { let pt = CGPoint(x: x, y: g.y(p[keyPath: v])); k == 0 ? path.move(to: pt) : path.addLine(to: pt) }
                    ctx.stroke(path, with: .color(bbColor.opacity(0.9)), style: StrokeStyle(lineWidth: 1, dash: dash))
                }
                line(\.upper, dash: [4, 3]); line(\.lower, dash: [4, 3]); line(\.middle, dash: [])
            }
        }

        // 거래량 + 캔들
        let bodyW = max(1, barW * 0.7)
        for k in g.lo...g.hi {
            let c = candles[k]
            let cx = g.x(Double(k))
            let color = c.isUp ? up : down
            let vh = CGFloat(c.v / g.vMax) * g.volH
            ctx.fill(Path(CGRect(x: cx - bodyW / 2, y: g.volTop + g.volH - vh, width: bodyW, height: max(vh, c.v > 0 ? 1 : 0))), with: .color(color.opacity(0.4)))
            var wick = Path(); wick.move(to: CGPoint(x: cx, y: g.y(c.h))); wick.addLine(to: CGPoint(x: cx, y: g.y(c.l)))
            ctx.stroke(wick, with: .color(color), lineWidth: 1)
            let top = g.y(max(c.o, c.c)), bot = g.y(min(c.o, c.c))
            ctx.fill(Path(CGRect(x: cx - bodyW / 2, y: top, width: bodyW, height: max(1, bot - top))), with: .color(color))
        }

        // 슈퍼트렌드 — 단일 선, 구간 색은 뒤 점의 추세 색(상승=빨강, 하락=파랑)
        if store.showSupertrend, store.st.count >= 2 {
            let pts = store.st.compactMap { p -> (CGPoint, STPoint)? in px(p.t).map { (CGPoint(x: $0, y: g.y(p.value)), p) } }
            for k in 1..<max(1, pts.count) {
                let a = pts[k - 1], b = pts[k]
                guard b.0.x > -barW, a.0.x < plotW + barW else { continue }
                var seg = Path(); seg.move(to: a.0); seg.addLine(to: b.0)
                ctx.stroke(seg, with: .color(b.1.isUp ? up : down), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        }

        // 보이는 범위의 최고가/최저가 마커(토스 스타일) — 최고=위 화살표(상승색), 최저=아래 화살표(하락색).
        // 라벨: "가격 (현재가 대비 %, 시각 KST)". 웹 buildHighLowMarkers 포팅.
        drawHighLowMarkers(ctx, g, up: up, down: down)

        // 평단선 / 미체결 주문선 / 현재가선
        if let avg = averagePrice, avg > g.pMin, avg < g.pMax {
            hLine(ctx, y: g.y(avg), width: plotW, color: .orange, dash: [4, 3])
            tag(ctx, "평단 " + Fmt.price(avg), y: g.y(avg), x: plotW, color: .orange)
        }
        for (i, l) in orderLines.enumerated() {
            let dragging = dragLine == i
            let color = l.isBuy ? up : down
            if dragging, let dp = dragPrice {
                hLine(ctx, y: g.y(l.price), width: plotW, color: color.opacity(0.3), dash: [2, 3])   // 원래 위치(희미하게)
                hLine(ctx, y: g.y(dp), width: plotW, color: color, dash: [6, 3])
                tag(ctx, Fmt.price(Tick.floor(dp)), y: g.y(dp), x: plotW, color: color)
                pill(ctx, "\(l.isBuy ? "매수" : "매도") 정정 → \(Fmt.price(Tick.floor(dp)))", y: g.y(dp), color: color)
            } else if l.price > g.pMin, l.price < g.pMax {
                hLine(ctx, y: g.y(l.price), width: plotW, color: color.opacity(0.85), dash: [6, 3])
                tag(ctx, Fmt.price(l.price), y: g.y(l.price), x: plotW, color: color)
                pill(ctx, "\(l.isBuy ? "매수" : "매도") \(l.quantity.map { Fmt.quantity($0) + "주" } ?? "")", y: g.y(l.price), color: color)
            }
        }
        if let last = candles.last, last.c > g.pMin, last.c < g.pMax {
            let col = last.isUp ? up : down
            let ly = g.y(last.c)
            hLine(ctx, y: ly, width: plotW, color: col.opacity(0.7), dash: [2, 3])
            tag(ctx, Fmt.price(last.c), y: ly, x: plotW, color: col)
            // 봉 마감 카운트다운(15분 이하 분봉) — 현재가 라벨 바로 아래에 같은 방향색으로
            if let now { drawCountdownPill(ctx, g, last: last, ly: ly, col: col, now: now) }
        }

        // 그림 — 시간·가격에 앵커링돼 팬/줌을 따라간다
        let drawStep = store.interval.seconds
        func drawStroke(_ s: DrawStroke) {
            if s.kind == .hline {
                guard s.price > g.pMin, s.price < g.pMax else { return }
                hLine(ctx, y: g.y(s.price), width: plotW, color: blue, dash: [], width: 1.5)
                return
            }
            var path = Path(), started = false
            for p in s.points {
                let pt = CGPoint(x: g.x(g.index(forTime: p.t, step: drawStep)), y: g.y(p.price))
                if started { path.addLine(to: pt) } else { path.move(to: pt); started = true }
            }
            ctx.stroke(path, with: .color(blue), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
        }
        store.strokes.forEach(drawStroke)
        if let a = active { drawStroke(a) }

        // 크로스헤어 (주문선/그리기 중에는 숨김)
        var legend = candles.last
        if let h = hover, dragLine == nil, session == nil, h.x >= 0, h.x <= plotW, h.y >= topPad, h.y <= topPad + g.priceH + g.volH + 8 {
            let idx = Int(g.index(atX: h.x).rounded())
            if idx >= 0, idx < candles.count {
                legend = candles[idx]
                let cx = g.x(Double(idx))
                var v = Path(); v.move(to: CGPoint(x: cx, y: topPad)); v.addLine(to: CGPoint(x: cx, y: size.height - timeH))
                ctx.stroke(v, with: .color(dim.opacity(0.6)), style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
                ctx.draw(Text(timeLabel(Date(timeIntervalSince1970: candles[idx].t), newDay: true, full: true)).font(.system(size: 12, weight: .medium)).foregroundColor(.white),
                         at: CGPoint(x: min(max(cx, 50), plotW - 50), y: size.height - timeH / 2), anchor: .center)
            }
            if h.y <= topPad + g.priceH {
                hLine(ctx, y: h.y, width: plotW, color: dim.opacity(0.6), dash: [3, 3])
                tag(ctx, Fmt.price(g.price(atY: h.y)), y: h.y, x: plotW, color: Color(white: 0.35))
            }
        }

        // OHLC 범례 — 라벨(O·H·L·C·거래량)은 회색, 값은 전봉 종가 대비 방향색(상승 빨강/하락 파랑/보합 기본색)
        if let c = legend {
            let prev = candles.firstIndex(where: { $0.t == c.t }).flatMap { $0 > 0 ? candles[$0 - 1].c : nil }
            let base = prev ?? c.o
            func tone(_ v: Double) -> Color { v > base ? up : v < base ? down : .primary }
            func part(_ label: String, _ value: String, _ color: Color) -> Text {
                Text(label + " ").foregroundColor(dim) + Text(value + "   ").foregroundColor(color)
            }
            var t = part("O", Fmt.price(c.o), tone(c.o)) + part("H", Fmt.price(c.h), tone(c.h))
                + part("L", Fmt.price(c.l), tone(c.l)) + part("C", Fmt.price(c.c), tone(c.c))
            if let prev, prev > 0 {
                let pct = (c.c - prev) / prev * 100
                t = t + Text(String(format: "%+.2f%%", pct) + "   ").foregroundColor(tone(c.c))
            }
            t = t + Text("거래량 ").foregroundColor(dim) + Text(Fmt.quantity(c.v)).foregroundColor(.primary)
            ctx.draw(t.font(.system(size: 13).monospacedDigit()), at: CGPoint(x: 4, y: topPad / 2), anchor: .leading)
        }
        if store.isLoadingOlder {
            ctx.draw(Text("과거 데이터 불러오는 중…").font(.system(size: 12)).foregroundColor(dim), at: CGPoint(x: 8, y: topPad + 10), anchor: .leading)
        }
    }


    // MARK: 고가·저가 마커

    nonisolated(unsafe) private static let markerTimeFormat: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        f.timeZone = TimeZone(identifier: "Asia/Seoul")
        f.dateFormat = "MM.dd HH:mm"
        return f
    }()

    private func drawHighLowMarkers(_ ctx: GraphicsContext, _ g: ChartGeometry, up: Color, down: Color) {
        let candles = g.candles
        guard let r = g.visibleIndexRange, r.count >= 2, let current = candles.last?.c else { return }
        let from = r.lowerBound, to = r.upperBound

        var hiI = from, loI = from
        for k in from...to {
            if candles[k].h > candles[hiI].h { hiI = k }
            if candles[k].l < candles[loI].l { loI = k }
        }

        func label(_ extreme: Double, _ t: Double) -> String {
            var pct = ""
            if current > 0, extreme > 0 {
                let p = (current - extreme) / extreme * 100
                pct = String(format: "%@%.1f%%, ", p >= 0 ? "+" : "", p)
            }
            let price = String(Fmt.price(extreme).dropFirst())   // "$" 제거 — 웹 formatMarkerPrice
            return "\(price) (\(pct)\(Self.markerTimeFormat.string(from: Date(timeIntervalSince1970: t))))"
        }

        func draw(_ idx: Int, isHigh: Bool, color: Color) {
            let c = candles[idx]
            let cx = g.x(Double(idx))
            let extremeY = g.y(isHigh ? c.h : c.l)
            let dir: CGFloat = isHigh ? -1 : 1     // 화살표가 캔들에서 멀어지는 방향(위/아래)
            let tip = extremeY + dir * 3, tail = extremeY + dir * 12
            var arrow = Path()
            arrow.move(to: CGPoint(x: cx, y: tip))
            arrow.addLine(to: CGPoint(x: cx - 4, y: tail)); arrow.addLine(to: CGPoint(x: cx + 4, y: tail)); arrow.closeSubpath()
            // tip 이 캔들에 가까운 쪽 → 화살표는 캔들을 향한다(최고=▼, 최저=▲)
            ctx.fill(arrow, with: .color(color))

            let text = ctx.resolve(Text(label(isHigh ? c.h : c.l, c.t)).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundColor(color))
            let w = text.measure(in: CGSize(width: 600, height: 30)).width
            let x = min(max(cx, w / 2 + 4), g.plotW - w / 2 - 4)
            let yText = isHigh ? max(tail - 3, ChartGeometry.topPad + 16) : min(tail + 3, ChartGeometry.topPad + g.priceH - 10)
            ctx.draw(text, at: CGPoint(x: x, y: yText), anchor: isHigh ? .bottom : .top)
        }
        draw(hiI, isHigh: true, color: up)
        draw(loI, isHigh: false, color: down)
    }

    /// 1초마다 갱신되는 봉 마감 카운트다운만 그리는 오버레이.
    private func drawCountdown(_ ctx: GraphicsContext, _ g: ChartGeometry, now: Date) {
        guard let last = g.candles.last, g.lo <= g.hi, last.c > g.pMin, last.c < g.pMax else { return }
        drawCountdownPill(ctx, g, last: last, ly: g.y(last.c), col: last.isUp ? Palette.up : Palette.down, now: now)
    }

    private func drawCountdownPill(_ ctx: GraphicsContext, _ g: ChartGeometry, last: Candle, ly: CGFloat, col: Color, now: Date) {
        guard let rem = remaining(last, now: now) else { return }
        let rect = CGRect(x: g.plotW, y: ly + 10, width: ChartGeometry.axisW - 2, height: 16)
        ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(col))
        ctx.draw(Text(rem).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundColor(.white), at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    // MARK: Helpers

    /// 봉 마감까지 남은 시간(15분 이하 분봉만). 봉 시작+길이 기준, 범위를 벗어나면 벽시계 경계로 폴백.
    private func remaining(_ last: Candle, now: Date) -> String? {
        let iv = store.interval
        guard iv.isIntraday, iv.seconds <= 900 else { return nil }
        let nowSec = now.timeIntervalSince1970
        var rem = last.t + iv.seconds - nowSec
        if rem <= 0 || rem > iv.seconds { rem = iv.seconds - nowSec.truncatingRemainder(dividingBy: iv.seconds) }
        return String(format: "%d:%02d", Int(rem) / 60, Int(rem) % 60)
    }

    private func hLine(_ ctx: GraphicsContext, y: CGFloat, width: CGFloat, color: Color, dash: [CGFloat], width lw: CGFloat = 1) {
        var p = Path(); p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: width, y: y))
        ctx.stroke(p, with: .color(color), style: StrokeStyle(lineWidth: lw, dash: dash))
    }

    private func tag(_ ctx: GraphicsContext, _ text: String, y: CGFloat, x: CGFloat, color: Color) {
        let rect = CGRect(x: x, y: y - 10, width: ChartGeometry.axisW - 2, height: 20)
        ctx.fill(Path(roundedRect: rect, cornerRadius: 3), with: .color(color))
        ctx.draw(Text(text).font(.system(size: 12, weight: .medium).monospacedDigit()).foregroundColor(.white), at: CGPoint(x: rect.midX, y: rect.midY), anchor: .center)
    }

    /// 주문선 좌측 라벨(매수/매도 수량)
    private func pill(_ ctx: GraphicsContext, _ text: String, y: CGFloat, color: Color) {
        let w = CGFloat(text.count) * 7.8 + 16
        let rect = CGRect(x: 6, y: y - 20, width: w, height: 18)
        ctx.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(color.opacity(0.9)))
        ctx.draw(Text(text).font(.system(size: 12, weight: .semibold)).foregroundColor(.white), at: CGPoint(x: rect.minX + 8, y: rect.midY), anchor: .leading)
    }

    private func niceTicks(_ lo: Double, _ hi: Double, target: Int) -> [Double] {
        let raw = (hi - lo) / Double(target)
        let mag = pow(10, floor(log10(raw)))
        let norm = raw / mag
        let step = (norm < 1.5 ? 1 : norm < 3.5 ? 2 : norm < 7.5 ? 5 : 10) * mag
        var out: [Double] = []
        var t = (lo / step).rounded(.up) * step
        while t <= hi { out.append(t); t += step }
        return out
    }

    private func timeLabel(_ d: Date, newDay: Bool, full: Bool = false) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ko_KR")
        switch store.interval {
        case .mo1: f.dateFormat = full ? "yyyy.M.d" : "yy.M"
        case .w1: f.dateFormat = full ? "yyyy.M.d" : "yy.M.d"
        case .d1: f.dateFormat = full ? "yyyy.M.d (E)" : "M/d"
        default: f.dateFormat = (full || newDay) ? "M/d HH:mm" : "HH:mm"
        }
        return f.string(from: d)
    }
}
