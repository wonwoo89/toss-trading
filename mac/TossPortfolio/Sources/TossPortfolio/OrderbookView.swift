import SwiftUI
import AppKit

/// 토스형 3열 사다리 호가창.
/// [매도잔량 | 가격(전일대비%) | 종목정보]   ← 매도 구간
/// [체결강도·체결 | 가격(전일대비%) | 매수잔량] ← 매수 구간
/// 가격을 누르면 주문폼 지정가로 입력된다.
struct OrderbookView: View {
    @EnvironmentObject var book: OrderbookModel
    @EnvironmentObject var order: OrderModel
    @EnvironmentObject var chart: ChartStore

    private let rowH: CGFloat = 48
    private let levels = 10            // 웹 DEPTH_LEVELS
    private let tradeRows = 14         // 웹 TRADE_ROWS
    private let infoMinH: CGFloat = 256   // 우측 종목정보 컬럼 최소 높이

    var body: some View {
        Card(radius: 18, padding: 12) {
            GeometryReader { geo in
                if RenderMode.offscreen {
                    content(width: geo.size.width)   // 오프스크린 렌더링(검증)은 ScrollView 내용을 못 그린다
                } else {
                    ScrollView { content(width: geo.size.width) }.scrollIndicators(.never)
                }
            }
        }
        .onAppear { book.setSymbol(chart.symbol); book.start() }
        .onDisappear { book.stop() }
        .onChange(of: chart.symbol) { _, s in book.setSymbol(s) }
    }

    // MARK: 본문

    private func content(width: CGFloat) -> some View {
        let bids = book.bids, asks = book.asks
        let asksAsc = Array(asks.sorted { $0.price < $1.price }.prefix(levels))
        let bidsDesc = Array(bids.sorted { $0.price > $1.price }.prefix(levels))
        let asksDisplay = Array(asksAsc.reversed())   // 매도는 위(높은가)→아래(최우선)
        let maxQty = max(1, (asksAsc + bidsDesc).map(\.quantity).max() ?? 1)
        let c1 = width / 3.15, c2 = width * 1.15 / 3.15
        // 웹 grid 의 auto 행 높이처럼: 호가 행 수와 우측 정보/체결 컬럼 중 큰 쪽에 맞춘다.
        let topH = max(CGFloat(asksDisplay.count) * rowH, infoMinH)
        let tradeCount = min(tradeRows, book.trades.count)
        let botH = max(CGFloat(bidsDesc.count) * rowH, 38 + CGFloat(max(tradeCount, 1)) * 23, 120)
        let prev = order.previousClose

        return VStack(spacing: 8) {
            if let err = book.errorMessage, !book.isLoaded {
                Text(err).font(.system(size: 12)).foregroundStyle(Palette.up).frame(maxWidth: .infinity, alignment: .leading)
            }
            VStack(spacing: 0) {
                // 매도 구간
                HStack(alignment: .top, spacing: 0) {
                    VStack(spacing: 0) { ForEach(asksDisplay.indices, id: \.self) { qtyRow(asksDisplay[$0], .ask, maxQty, c1) } }
                        .frame(width: c1, height: topH, alignment: .bottom)
                    priceColumn(asksDisplay, prev: prev, emptyText: "매도호가 없음", top: true)
                        .frame(width: c2, height: topH, alignment: .bottom)
                    infoColumn(prev: prev, bids: bids, asks: asks)
                        .frame(width: c3(width, c1, c2), height: topH, alignment: .top).clipped()
                }
                Divider()
                // 매수 구간
                HStack(alignment: .top, spacing: 0) {
                    tradesColumn(bids: bids, asks: asks, height: botH)
                        .frame(width: c1, height: botH, alignment: .top).clipped()
                    priceColumn(bidsDesc, prev: prev, emptyText: "매수호가 없음", top: false)
                        .frame(width: c2, height: botH, alignment: .top)
                    VStack(spacing: 0) { ForEach(bidsDesc.indices, id: \.self) { qtyRow(bidsDesc[$0], .bid, maxQty, c1) } }
                        .frame(width: c3(width, c1, c2), height: botH, alignment: .top)
                }
            }
            footer(bids: bids, asks: asks)
        }
    }

    private func c3(_ w: CGFloat, _ c1: CGFloat, _ c2: CGFloat) -> CGFloat { max(0, w - c1 - c2) }

    // MARK: 잔량 / 가격 열

    private enum Side { case ask, bid }

    private func qtyRow(_ r: BookLevel, _ side: Side, _ maxQty: Double, _ colW: CGFloat) -> some View {
        let frac = min(1, r.quantity / maxQty)
        let color = side == .ask ? Palette.down : Palette.up   // 웹: 매도 바=down(파랑), 매수 바=up(빨강)
        return ZStack(alignment: side == .ask ? .trailing : .leading) {
            RoundedRectangle(cornerRadius: 5).fill(color.opacity(0.22))
                .frame(width: max(4, (colW - 12) * frac), height: rowH * 0.48)
                .padding(.horizontal, 6)
            Text(Fmt.quantity(r.quantity)).font(.system(size: 14).monospacedDigit())
                .padding(.horizontal, 10)
        }
        .frame(maxWidth: .infinity, minHeight: rowH, maxHeight: rowH, alignment: side == .ask ? .trailing : .leading)
    }

    private func priceColumn(_ rows: [BookLevel], prev: Double?, emptyText: String, top: Bool) -> some View {
        VStack(spacing: 0) {
            if rows.isEmpty {
                Text(emptyText).font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: rowH)
            } else {
                ForEach(rows.indices, id: \.self) { PriceCell(level: rows[$0], prev: prev, height: rowH) { order.selectLimitPrice($0) } }
            }
        }
        .background(
            UnevenRoundedRectangle(topLeadingRadius: top ? 10 : 0, bottomLeadingRadius: top ? 0 : 10,
                                   bottomTrailingRadius: top ? 0 : 10, topTrailingRadius: top ? 10 : 0)
                .fill(Color.primary.opacity(0.05))
        )
    }

    // MARK: 종목 정보 / 체결 열

    private func infoColumn(prev: Double?, bids: [BookLevel], asks: [BookLevel]) -> some View {
        let day = Micro.daySummary(chart.candles, interval: chart.interval)
        let bb = Micro.bestBid(bids), ba = Micro.bestAsk(asks)
        var mid: Double?, micro: Double?
        if let bb, let ba, bb > 0, ba > 0 {
            mid = (bb + ba) / 2
            let bidQ = bids.first { $0.price == bb }?.quantity ?? 0, askQ = asks.first { $0.price == ba }?.quantity ?? 0
            let denom = askQ + bidQ
            // 마이크로프라이스: 반대편 잔량으로 가중한 공정가(잔량이 적은 쪽으로 치우침 → 단기 방향 힌트)
            micro = denom > 0 ? (bb * askQ + ba * bidQ) / denom : mid
        }
        func dir(_ p: Double?) -> Color? {
            guard let p, let prev, prev > 0 else { return nil }
            return p > prev ? Palette.up : p < prev ? Palette.down : nil
        }
        return VStack(alignment: .leading, spacing: 0) {
            group { infoRow("전일종가", prev.flatMap { $0 > 0 ? Fmt.price($0) : nil }) }
            Divider()
            group {
                infoRow("시작", day.map { Fmt.price($0.open) }, dir(day?.open))
                infoRow("최고", day.map { Fmt.price($0.high) }, dir(day?.high))
                infoRow("최저", day.map { Fmt.price($0.low) }, dir(day?.low))
                infoRow("거래량", day.map { Micro.volumeKr($0.volume) })
            }
            Divider()
            group {
                infoRow("VWAP", day?.vwap.map(Fmt.price))
                infoRow("중간값", mid.map(Fmt.price))
                infoRow("마이크로", micro.map(Fmt.price))
                    .help("마이크로프라이스: 양측 잔량으로 가중한 공정가. 중간값보다 한쪽으로 치우치면 그 방향으로의 단기 압력을 시사.")
            }
        }
        .padding(.leading, 8)
    }

    private func group<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { c() }.padding(.vertical, 6)
    }

    private func infoRow(_ label: String, _ value: String?, _ color: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 2)
            Text(value ?? "—").font(.system(size: 14, weight: .semibold).monospacedDigit())
                .foregroundStyle(color ?? .primary).lineLimit(1).minimumScaleFactor(0.7)
        }
    }

    private func tradesColumn(bids: [BookLevel], asks: [BookLevel], height: CGFloat) -> some View {
        let ticks = book.trades
        let flow = Micro.tradeFlow(ticks, bids: bids, asks: asks)
        let strength: Double? = flow.sell > 0 ? flow.buy / flow.sell * 100 : nil
        let rows = max(1, min(tradeRows, Int((height - 34) / 23)))
        let list = Array(Micro.classify(ticks, bids: bids, asks: asks).prefix(rows))
        return VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("체결강도").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer(minLength: 2)
                Text(strength.map { String(format: "%.2f%%", $0) } ?? "—")
                    .font(.system(size: 14, weight: .semibold).monospacedDigit())
                    .foregroundStyle(strength.map { $0 >= 100 ? Palette.up : Palette.down } ?? .primary)
            }
            .padding(.vertical, 6)
            if list.isEmpty {
                Text("체결 없음").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ForEach(list) { t in
                    HStack {
                        Text(Fmt.price(t.price)).font(.system(size: 14).monospacedDigit())
                        Spacer(minLength: 2)
                        Text(Fmt.quantity(t.quantity)).font(.system(size: 14).monospacedDigit())
                            .foregroundStyle(t.side == .buy ? Palette.up : t.side == .sell ? Palette.down : .primary)
                    }
                    .frame(height: 23)
                }
            }
        }
        .padding(.trailing, 10).padding(.leading, 2)
    }

    // MARK: 하단 요약

    private func footer(bids: [BookLevel], asks: [BookLevel]) -> some View {
        let bidTotal = bids.reduce(0) { $0 + $1.quantity }, askTotal = asks.reduce(0) { $0 + $1.quantity }
        let total = bidTotal + askTotal
        let bidPct = Int(((total > 0 ? bidTotal / total : 0.5) * 100).rounded())
        let flow = Micro.tradeFlow(book.trades, bids: bids, asks: asks)
        func stat(_ label: String, _ value: Text) -> some View {
            VStack(alignment: .leading, spacing: 1) {
                Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
                value.font(.system(size: 14, weight: .semibold).monospacedDigit()).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        return LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], alignment: .leading, spacing: 6) {
            stat("매수/매도 잔량",
                 Text(Fmt.quantity(bidTotal)).foregroundColor(Palette.up) + Text(" / ") + Text(Fmt.quantity(askTotal)).foregroundColor(Palette.down))
            stat("불균형", Text("매수 \(bidPct)%").foregroundColor(bidPct >= 55 ? Palette.up : bidPct <= 45 ? Palette.down : .primary))
            stat("스프레드", Text(Micro.spreadText(bids: bids, asks: asks)))
            stat("체결 흐름", Text(flow.text))
        }
        .padding(.top, 4)
    }
}

/// 가격 셀 — 누르면 지정가 입력. 전일대비 방향으로 색·% 표시.
private struct PriceCell: View {
    let level: BookLevel
    let prev: Double?
    let height: CGFloat
    let onTap: (Double) -> Void
    @State private var hovering = false

    private var color: Color {
        guard let prev, prev > 0 else { return .primary }
        return level.price > prev ? Palette.up : level.price < prev ? Palette.down : .primary
    }
    private var pct: String? {
        guard let prev, prev > 0 else { return nil }
        let p = (level.price - prev) / prev * 100
        return String(format: "%@%.2f%%", p > 0 ? "+" : "", p)
    }

    var body: some View {
        Button { onTap(level.price) } label: {
            VStack(spacing: 0) {
                Text(Fmt.price(level.price)).font(.system(size: 16, weight: .bold).monospacedDigit())
                if let pct { Text(pct).font(.system(size: 12)).opacity(0.85) }
            }
            .foregroundStyle(color)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height)
            .background(hovering ? Color.accentColor.opacity(0.10) : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help("누르면 지정가로 입력")
    }
}

// MARK: - 주문폼 / 호가창 세로 분할(드래그로 비율 조절, 더블클릭 = 초기화)

struct VSplit<Top: View, Bottom: View>: View {
    @AppStorage("orderColumn.splitRatio") private var ratio: Double = 0.62
    @State private var dragStart: Double?
    let top: Top
    let bottom: Bottom
    init(@ViewBuilder top: () -> Top, @ViewBuilder bottom: () -> Bottom) { self.top = top(); self.bottom = bottom() }

    private let handleH: CGFloat = 14
    private let minTop: CGFloat = 300, minBottom: CGFloat = 220

    var body: some View {
        GeometryReader { geo in
            let h = geo.size.height
            let topH = min(max(h * ratio, minTop), max(minTop, h - minBottom - handleH))
            VStack(spacing: 0) {
                top.frame(height: topH)
                Capsule().fill(Color.primary.opacity(0.18)).frame(width: 40, height: 4)
                    .frame(maxWidth: .infinity).frame(height: handleH)
                    .contentShape(Rectangle())
                    .onHover { $0 ? NSCursor.resizeUpDown.push() : NSCursor.pop() }
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { v in
                                if dragStart == nil { dragStart = ratio }
                                ratio = min(0.85, max(0.25, (dragStart ?? ratio) + Double(v.translation.height / max(h, 1))))
                            }
                            .onEnded { _ in dragStart = nil }
                    )
                    .onTapGesture(count: 2) { ratio = 0.62 }
                    .help("드래그해서 주문/호가 높이 조절 · 더블클릭하면 초기화")
                bottom.frame(height: max(0, h - topH - handleH))
            }
        }
    }
}
