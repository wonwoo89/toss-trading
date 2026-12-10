import SwiftUI

struct ChartScreen: View {
    @EnvironmentObject var chart: ChartStore
    @EnvironmentObject var portfolio: PortfolioStore
    @EnvironmentObject var index: StockIndex
    @EnvironmentObject var order: OrderModel
    @EnvironmentObject var events: OrderEvents
    @State private var showOptions = false
    @State private var revision: (line: ChartOrderLine, price: Double)?
    /// true: 데스크톱 카드 안에 들어가는 형태 — 바깥 여백·안내 문구를 줄이고 차트 배경도 카드에 맡긴다.
    var embedded = false

    private var average: Double? {
        portfolio.holdings.first { $0.symbol.uppercased() == chart.symbol }?.averagePrice
    }

    /// 현재 종목의 미체결 지정가 주문 → 차트 점선(매수=상승색, 매도=하락색)
    private var orderLines: [ChartOrderLine] {
        portfolio.openOrders.compactMap { o in
            guard o.symbol.uppercased() == chart.symbol, o.orderType == "LIMIT", let p = o.price, p > 0 else { return nil }
            return ChartOrderLine(id: o.orderId, isBuy: o.isBuy, price: p, quantity: o.quantity.map { max(0, $0 - (o.filledQuantity ?? 0)) })
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                SymbolSearchField()
                Picker("", selection: Binding(get: { chart.interval }, set: { chart.setInterval($0) })) {
                    ForEach(CandleInterval.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
                Button { Task { await chart.reload() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("다시 불러오기")
                drawTools
                Button { showOptions.toggle() } label: { Image(systemName: "slider.horizontal.3") }
                    .buttonStyle(.borderless).help("차트 표시 옵션")
                    .popover(isPresented: $showOptions, arrowEdge: .bottom) { ChartOptionsView().environmentObject(chart) }
            }
            .zIndex(10)

            if let last = chart.candles.last {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(chart.symbol).font(.system(size: 17).weight(.semibold))
                    if let name = index.name(for: chart.symbol) { Text(name).font(.system(size: 14)).foregroundStyle(.secondary).lineLimit(1) }
                    Text(Fmt.price(last.c)).font(.system(size: 17).monospacedDigit())
                    if let prev = chart.candles.dropLast().last?.c, prev > 0 {
                        let diff = last.c - prev
                        Text("\(Fmt.signedUsd(diff)) (\(String(format: "%+.2f%%", diff / prev * 100)))")
                            .font(.system(size: 14).monospacedDigit()).foregroundStyle(Palette.pl(diff))
                    }
                    Spacer()
                    freshness
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let err = chart.errorMessage {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 14)).foregroundStyle(Palette.up).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            ZStack {
                CandleChartView(
                    store: chart, averagePrice: average, orderLines: orderLines,
                    onReviseRequest: { line, price in revision = (line, price) },
                    onPickPrice: { order.selectLimitPrice($0) }
                )
                    .background(RoundedRectangle(cornerRadius: embedded ? 12 : 10).fill(Color(nsColor: .controlBackgroundColor)))
                    .clipShape(RoundedRectangle(cornerRadius: embedded ? 12 : 10))
                if chart.isLoading {
                    ProgressView().controlSize(.large)
                } else if chart.symbol.isEmpty {
                    Text("티커를 입력하거나 포트폴리오에서 종목을 선택하세요.").foregroundStyle(.secondary)
                }
            }

            if !chart.symbol.isEmpty { MarketContextView() }

            Text(chart.drawMode ? "그리기 모드: 드래그로 선 그리기(거의 수평이면 수평선) · 짧게 클릭하면 그 가격이 지정가로 입력"
                                : "드래그/좌우 스크롤: 이동 · 핀치/세로 스크롤: 확대·축소 · 점선 주문선을 끌어 지정가 정정")
                .font(.system(size: 12)).foregroundStyle(.tertiary)
        }
        .alert("지정가 정정", isPresented: Binding(get: { revision != nil }, set: { if !$0 { revision = nil } }), presenting: revision.map { _ in true }) { _ in
            Button("정정") {
                if let r = revision { Task { await order.revise(r.line, newPrice: r.price, portfolio: portfolio, chart: chart, events: events) } }
            }
            Button("취소", role: .cancel) {}
        } message: { _ in
            if let r = revision {
                Text("\(r.line.isBuy ? "매수" : "매도") 지정가를 \(Fmt.price(r.line.price)) → \(Fmt.price(r.price))(으)로 정정할까요?\n기존 주문을 취소한 뒤 같은 수량으로 재주문합니다.")
            }
        }
        .padding(.horizontal, embedded ? 0 : 16).padding(.bottom, embedded ? 0 : 12)
        .onAppear {
            chart.startPolling()
            if chart.symbol.isEmpty {
                // 마지막으로 본 종목 → 없으면 첫 보유 종목
                if let last = UserDefaults.standard.string(forKey: "lastSymbol"), !last.isEmpty { chart.open(last) }
                else if let first = portfolio.holdings.first { chart.open(first.symbol) }
            }
        }
        .onDisappear { chart.stopPolling() }
    }
}

extension ChartScreen {
    /// 그리기 도구: 펜 토글 · 되돌리기 · 모두 지우기
    var drawTools: some View {
        HStack(spacing: 4) {
            Button { chart.drawMode.toggle() } label: {
                Image(systemName: chart.drawMode ? "pencil.circle.fill" : "pencil.circle").foregroundStyle(chart.drawMode ? Color.accentColor : .secondary)
            }
            .buttonStyle(.borderless).help("그리기 모드 — 드래그로 선을 그립니다(거의 수평이면 수평선)")
            if !chart.strokes.isEmpty {
                Button { chart.undoStroke() } label: { Image(systemName: "arrow.uturn.backward") }.buttonStyle(.borderless).help("마지막 그림 지우기")
                Button { chart.clearStrokes() } label: { Image(systemName: "trash") }.buttonStyle(.borderless).help("그림 모두 지우기")
            }
        }
    }
}

/// 차트 표시 옵션(웹 ChartOptionsMenu): 볼린저밴드 · 슈퍼트렌드 · 매물대(총량/업·다운, 구간 수).
struct ChartOptionsView: View {
    @EnvironmentObject var chart: ChartStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("차트 표시 옵션").font(.system(size: 15, weight: .bold))
            Toggle("볼린저밴드", isOn: $chart.showBollinger).help("볼린저밴드(20, 2) 표시")
            Toggle("슈퍼트렌드", isOn: $chart.showSupertrend).help("ATR 추세선 — 상승=빨강, 하락=파랑")
            Toggle("매물대 분석", isOn: $chart.showVolumeProfile).help("가격대별 누적 거래량을 차트 좌측에 표시(거래량이 많을수록 진하게)")
            if chart.showVolumeProfile {
                VStack(alignment: .leading, spacing: 8) {
                    Picker("", selection: $chart.vpMode) {
                        Text("총량").tag(VolumeProfileMode.total)
                        Text("업/다운").tag(VolumeProfileMode.updown)
                    }.pickerStyle(.segmented).labelsHidden()
                    Stepper(value: $chart.vpBins, in: 5...120, step: 5) {
                        Text("매물대 구간 \(chart.vpBins)").font(.system(size: 14).monospacedDigit())
                    }
                }
                .padding(.leading, 18)
            }
        }
        .toggleStyle(.checkbox)
        .padding(14).frame(width: 240)
    }
}

extension ChartScreen {
    /// 갱신 상태 — 정상이면 주기, 5초 이상 새 데이터가 없거나 폴링이 실패하면 주황색으로 지연·사유를 보여준다.
    var freshness: some View {
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let age = chart.lastUpdate.map { tl.date.timeIntervalSince($0) }
            let stale = (age ?? 0) > 5 || chart.pollError != nil
            Text("\(chart.interval.label)봉 · \(String(format: "%g", chart.interval.pollSeconds))초마다 갱신"
                 + (stale ? (age.map { " · \(Int($0))초 전 데이터" } ?? "") : ""))
                .font(.system(size: 12)).foregroundStyle(stale ? Color.orange : .secondary)
                .help(chart.pollError.map { "갱신 실패: \($0)" } ?? "")
        }
    }
}
