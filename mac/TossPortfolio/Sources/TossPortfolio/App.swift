import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var activity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 실시간 시세 앱이므로 App Nap(가려지거나 비활성일 때 타이머 지연)을 끈다. 시스템 잠자기는 허용.
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep], reason: "실시간 시세 갱신")
        PollKick.install()
        if CommandLine.arguments.contains("--check") { Task { @MainActor in await runCheck() } }
        if let i = CommandLine.arguments.firstIndex(of: "--check-context") {
            let sym = CommandLine.arguments.dropFirst(i + 1).first ?? "AAPL"
            Task { @MainActor in await runContextCheck(sym) }
        }
        if CommandLine.arguments.contains("--check-viewport") { Task { @MainActor in runViewportCheck() } }
        if let i = CommandLine.arguments.firstIndex(of: "--check-stores") {
            let a = Array(CommandLine.arguments.dropFirst(i + 1))
            Task { @MainActor in await runStoreCheck(a.first ?? "AAPL", seconds: Double(a.count > 1 ? a[1] : "") ?? 15) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--check-live") {
            let a = Array(CommandLine.arguments.dropFirst(i + 1))
            Task { @MainActor in await runLiveCheck(a.first ?? "AAPL", seconds: Double(a.count > 1 ? a[1] : "") ?? 25) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--check-poll") {
            let sym = CommandLine.arguments.dropFirst(i + 1).first ?? "AAPL"
            Task { @MainActor in await runPollCheck(sym) }
        }
        if CommandLine.arguments.contains("--check-history") { Task { @MainActor in await runHistoryCheck() } }
        if let i = CommandLine.arguments.firstIndex(of: "--check-search") {
            let q = CommandLine.arguments.dropFirst(i + 1).joined(separator: " ")
            Task { @MainActor in await runSearchCheck(q.isEmpty ? "애플" : q) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--check-book") {
            let sym = CommandLine.arguments.dropFirst(i + 1).first ?? "AAPL"
            Task { @MainActor in await runBookCheck(sym) }
        }
        if CommandLine.arguments.contains("--check-halts") {
            Task { @MainActor in
                do {
                    let all = try await TradeHalts.fetch()
                    let by = TradeHalts.latestBySymbol(all)
                    let active = by.values.filter(\.isActive).sorted { $0.symbol < $1.symbol }
                    print("PASS halts: items=\(all.count) symbols=\(by.count) active=\(active.count)")
                    for h in active.prefix(8) { print("  \(h.symbol) \(h.reasonCode) \(h.reasonLabel) halted=\(h.haltedAt.map { "\($0)" } ?? "—")") }
                    if all.contains(where: { $0.haltedAt == nil }) { print("FAIL: haltedAt 파싱 실패 항목 있음") }
                } catch { print("FAIL halts: \(error.localizedDescription)") }
                exit(0)
            }
        }
        if CommandLine.arguments.contains("--check-takeprofit") {
            // 평단 $0.193 · 2549주 · 현재가 $0.1789 (비용 스냅샷 포함) — 센트 올림으로 목표가가 부풀려지지 않아야 한다.
            var h = CostContext(nil)
            h.holdingQuantity = 2549; h.grossProfitLoss = -35.96; h.profitLossCostDrag = 0.79; h.referencePrice = 0.1789
            for t in [1.0, 3, 5, 10, 20] {
                let p = TakeProfit.sellPrice(avg: 0.193, qty: 2549, targetPct: t, cost: h, commissionPct: 0.1)
                let e = TakeProfit.estimate(avg: 0.193, qty: 2549, sellPrice: p, cost: h, reference: 0.1789, commissionPct: 0.1)
                print(String(format: "target %4.1f%% -> $%.4f  estimate %.2f%%", t, p, e?.ratePercent ?? .nan))
            }
            exit(0)
        }
        if let i = CommandLine.arguments.firstIndex(of: "--check-order") {
            let sym = CommandLine.arguments.dropFirst(i + 1).first ?? "AAPL"
            Task { @MainActor in await runOrderCheck(sym) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--render-window") {
            let a = Array(CommandLine.arguments.dropFirst(i + 1))
            Task { @MainActor in await runRenderWindow(w: Double(a.first ?? "") ?? 1280, h: Double(a.count > 1 ? a[1] : "") ?? 820, out: a.count > 2 ? a[2] : "window.png", tab: a.count > 3 ? a[3] : "") }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--render-chart") {
            let a = Array(CommandLine.arguments.dropFirst(i + 1))
            Task { @MainActor in await runRender(symbol: a.first ?? "AAPL", interval: a.count > 1 ? a[1] : "5m", out: a.count > 2 ? a[2] : "chart.png") }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--check-chart") {
            let sym = CommandLine.arguments.dropFirst(i + 1).first ?? "AAPL"
            Task { @MainActor in await runChartCheck(sym) }
        }
        // `swift run` 로 띄워도 Dock 아이콘·포커스를 가지는 일반 앱으로 동작.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

enum Tab { case portfolio, chart, order, book }

final class Nav: ObservableObject {
    @Published var tab: Tab = .portfolio        // 좁은 창: 하단 탭
    @Published var sideTab: Tab = .order        // 중간 폭: 우측 패널 전환(.order / .portfolio)
    @Published var focusSearchTick = 0          // "/" 단축키로 종목 검색창 포커스
}

/// 창 폭 브레이크포인트 — 웹(≥1281 3열, 1101~1280 2열, 그 아래 모바일)에 대응.
private let threeColumnBreakpoint: CGFloat = 1320
private let twoColumnBreakpoint: CGFloat = 900
private let sidebarWidth: CGFloat = 360   // 웹 320 — 글꼴 +2pt 에 맞춰 확대
private let topBarHeight: CGFloat = 28     // 타이틀바 줄 높이
private let orderColumnWidth: CGFloat = 410   // 웹 375 — 글꼴 +2pt 에 맞춰 확대

struct RootView: View {
    @EnvironmentObject var nav: Nav
    @EnvironmentObject var portfolio: PortfolioStore
    @EnvironmentObject var order: OrderModel
    @EnvironmentObject var chart: ChartStore

    var body: some View {
        GeometryReader { geo in
            if geo.size.width >= threeColumnBreakpoint { threeColumns }
            else if geo.size.width >= twoColumnBreakpoint { twoColumns }
            else { compact }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        // 숨김 타이틀바의 안전영역까지 콘텐츠를 올려, 상단 바가 신호등 버튼과 같은 줄에 오게 한다.
        .ignoresSafeArea(.container, edges: .top)
        .task { ShortcutRouter.shared.install(order: order, portfolio: portfolio, chart: chart, nav: nav) }
    }

    private var chartCard: some View { Card(radius: 18, padding: 14) { ChartScreen(embedded: true) } }

    /// 상단 바 — 타이틀바 줄(신호등 버튼과 같은 높이)의 우측에 단축키·테마 버튼.
    private var topBar: some View {
        HStack(spacing: 14) {
            Spacer()
            ShortcutsHelpButton()
            ThemeMenu()
        }
        .padding(.horizontal, 16).frame(height: topBarHeight)
    }

    /// 넓은 창: [차트 | 주문폼(375) | 포트폴리오(320)] — 웹 데스크톱 3열과 동일한 순서.
    private var threeColumns: some View {
        VStack(spacing: 0) {
            topBar
            HStack(alignment: .top, spacing: 16) {
                chartCard
                // 웹 주문 컬럼: 주문폼 위 + 호가 아래(드래그로 높이 조절)
                VSplit { OrderFormView() } bottom: { OrderbookView() }.frame(width: orderColumnWidth)
                PortfolioView(sidebar: true).frame(width: sidebarWidth)
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
    }

    /// 중간 폭: [차트 | 우측 패널(주문 ↔ 포트폴리오 전환)].
    private var twoColumns: some View {
        VStack(spacing: 0) {
            topBar
            HStack(alignment: .top, spacing: 16) {
                chartCard
                VStack(spacing: 10) {
                    Picker("", selection: $nav.sideTab) {
                        Text("주문").tag(Tab.order)
                        Text("호가").tag(Tab.book)
                        Text("포트폴리오").tag(Tab.portfolio)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                    switch nav.sideTab {
                    case .portfolio: PortfolioView(sidebar: true)
                    case .book: OrderbookView()
                    default: OrderFormView()
                    }
                }
                .frame(width: 400)
            }
            .padding(.horizontal, 16).padding(.bottom, 16)
        }
    }

    /// 좁은 창: 탭 전환(모바일 웹과 유사).
    private var compact: some View {
        VStack(spacing: 0) {
            // 숨김 타이틀바 영역(트래픽 라이트 높이)에 탭 전환을 둔다.
            Picker("", selection: $nav.tab) {
                Text("포트폴리오").tag(Tab.portfolio)
                Text("차트").tag(Tab.chart)
                Text("호가").tag(Tab.book)
                Text("주문").tag(Tab.order)
            }
            .pickerStyle(.segmented).labelsHidden()
            .frame(width: 340)
            .frame(maxWidth: .infinity).frame(height: topBarHeight)
            .overlay(alignment: .trailing) {
                HStack(spacing: 14) { ShortcutsHelpButton(); ThemeMenu() }.padding(.trailing, 14)
            }

            switch nav.tab {
            case .portfolio: PortfolioView()
            case .chart: ChartScreen()
            case .book: OrderbookView().padding(.horizontal, 16).padding(.bottom, 16)
            case .order: OrderFormView().padding(.horizontal, 16).padding(.bottom, 16)
            }
        }
    }
}

@main
struct TossPortfolioApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var store = PortfolioStore()
    @StateObject private var chart = ChartStore()
    @StateObject private var nav = Nav()
    @StateObject private var order = OrderModel()
    @StateObject private var book = OrderbookModel()
    @StateObject private var stockIndex = StockIndex()
    @StateObject private var recents = RecentSearches()
    @StateObject private var events = OrderEvents()
    @StateObject private var marketCtx = MarketContextModel()
    @StateObject private var theme = ThemeStore()

    var body: some Scene {
        WindowGroup("Toss 포트폴리오") {
            RootView()
                .environmentObject(store)
                .environmentObject(chart)
                .environmentObject(nav)
                .environmentObject(order)
                .environmentObject(book)
                .environmentObject(stockIndex)
                .environmentObject(recents)
                .environmentObject(events)
                .environmentObject(marketCtx)
                .environmentObject(theme)
                .overlay(alignment: .topTrailing) { ToastStack().environmentObject(events) }
                .task {
                    events.prepareSystemNotifications()
                    store.onOpenOrders = { events.update(openOrders: $0) }
                }
                .task { await stockIndex.warmUpIfNeeded() }
                // 검색·보유 종목 클릭·단축키 등 경로와 무관하게, 차트로 본 종목을 최근 목록에 기록
                .onChange(of: chart.symbol) { _, sym in
                    guard !sym.isEmpty else { return }
                    recents.add(sym, name: stockIndex.name(for: sym) ?? store.holdings.first { $0.symbol.uppercased() == sym }?.name)
                }
                .font(.system(size: 15))   // 기본 글꼴 13 → 15pt
                .frame(minWidth: 520, minHeight: 520)
                .onAppear { store.start() }
        }
        .windowStyle(.hiddenTitleBar)   // 타이틀바를 없애 상단을 슬림하게(트래픽 라이트만 남김)
        .defaultSize(width: 1280, height: 820)
    }
}

/// `TossPortfolio --check`: UI 없이 API 호출·매핑만 검증하고 종료(종목명 등 개인 정보는 출력하지 않음).
@MainActor
func runCheck() async {
    let store = PortfolioStore()
    await store.refresh()
    if let e = store.errorMessage {
        print("FAIL: \(e)")
        exit(1)
    }
    print("OK holdings=\(store.holdings.count) openOrders=\(store.openOrders.count) buyingPower=\(store.buyingPower != nil) totalMV=\(Fmt.usd(store.totalMarketValue)) pl=\(Fmt.profitLoss(amount: store.totalProfitLoss, rate: store.totalProfitLossRate))")
    exit(0)
}

/// `TossPortfolio --check-chart AAPL`: 인터벌별 캔들 조회·집계를 검증하고 종료.
@MainActor
func runChartCheck(_ symbol: String) async {
    guard case .success(let client) = TossClient.shared else { print("FAIL: 자격증명"); exit(1) }
    for iv in CandleInterval.allCases {
        do {
            let r = try await client.fetchCandles(symbol: symbol, interval: iv, count: iv.defaultCount)
            let last = r.candles.last
            print("\(iv.rawValue): n=\(r.candles.count) next=\(r.nextBefore != nil) last=\(last.map { "\($0.label) O\($0.o) H\($0.h) L\($0.l) C\($0.c) V\($0.v)" } ?? "-")")
        } catch {
            print("\(iv.rawValue): FAIL \(error.localizedDescription)")
        }
    }
    exit(0)
}

/// `TossPortfolio --render-chart AAPL 5m out.png`: 차트를 오프스크린 PNG 로 렌더링(시각 검증용).
@MainActor
func runRender(symbol: String, interval: String, out: String) async {
    let store = ChartStore()
    store.symbol = symbol.uppercased()
    store.interval = CandleInterval(rawValue: interval) ?? .m5
    await store.reload()
    // 검증용: 모든 지표 켜기 + 가상의 미체결 주문선(현재가 ±1%) + 그림 1개
    store.showBollinger = true; store.showSupertrend = true; store.showVolumeProfile = true; store.vpMode = .updown
    if let last = store.candles.last {
        let t = last.t, step = store.interval.seconds
        store.strokes = [
            DrawStroke(kind: .hline, price: last.c * 1.0035, points: []),
            DrawStroke(kind: .free, price: last.c, points: (0..<12).map { DrawPoint(t: t - Double(30 - $0 * 2) * step, price: last.c * (0.9985 + 0.0004 * Double($0))) }),
        ]
    }
    let lines: [ChartOrderLine] = store.candles.last.map { [
        ChartOrderLine(id: "b", isBuy: true, price: ($0.c * 0.9988 * 100).rounded() / 100, quantity: 5),
        ChartOrderLine(id: "s", isBuy: false, price: ($0.c * 1.0022 * 100).rounded() / 100, quantity: 3),
    ] } ?? []
    let view = CandleChartView(store: store, averagePrice: store.candles.last.map { ($0.c * 0.9995 * 100).rounded() / 100 }, orderLines: lines, interactive: false)
        .frame(width: 900, height: 520)
        .background(Color(nsColor: .controlBackgroundColor))
        .environment(\.colorScheme, .dark)
    let r = ImageRenderer(content: view)
    r.scale = 2
    guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { print("FAIL render"); exit(1) }
    try? png.write(to: URL(fileURLWithPath: out))
    print("rendered n=\(store.candles.count) err=\(store.errorMessage ?? "none")")
    exit(0)
}

/// `TossPortfolio --render-window 1280 820 out.png`: 전체 화면을 해당 창 크기로 오프스크린 렌더링(반응형 검증용).
@MainActor
func runRenderWindow(w: Double, h: Double, out: String, tab: String = "") async {
    RenderMode.offscreen = true
    let portfolio = PortfolioStore()
    await portfolio.refresh()
    let chart = ChartStore()
    chart.symbol = portfolio.holdings.first?.symbol.uppercased() ?? "AAPL"
    await chart.reload()
    let nav = Nav()
    if tab == "order" { nav.tab = .order } else if tab == "chart" { nav.tab = .chart } else if tab == "book" { nav.tab = .book }
    let order = OrderModel()
    order.setSymbol(chart.symbol)
    await order.refreshAll()
    let book = OrderbookModel()
    book.setSymbol(chart.symbol)
    await book.refresh()
    let view = RootView()
        .environmentObject(portfolio).environmentObject(chart).environmentObject(nav).environmentObject(order).environmentObject(book)
        .environmentObject(StockIndex()).environmentObject(RecentSearches()).environmentObject(OrderEvents()).environmentObject(MarketContextModel()).environmentObject(ThemeStore())
        .font(.system(size: 15))
        .frame(width: w, height: h)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.colorScheme, ProcessInfo.processInfo.environment["RENDER_LIGHT"] == "1" ? .light : .dark)
    let r = ImageRenderer(content: view)
    r.scale = 1
    guard let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { print("FAIL render"); exit(1) }
    try? png.write(to: URL(fileURLWithPath: out))
    print("rendered \(Int(w))x\(Int(h)) holdings=\(portfolio.holdings.count) candles=\(chart.candles.count)")
    exit(0)
}

/// `TossPortfolio --check-order AAPL`: 시세·매도가능수량·수수료 조회와 주문 페이로드 생성/계산만 검증한다.
/// 주문은 절대 전송하지 않는다(createOrder 호출 없음).
@MainActor
func runOrderCheck(_ symbol: String) async {
    let portfolio = PortfolioStore()
    await portfolio.refresh()
    let m = OrderModel()
    m.setSymbol(symbol)
    await m.refreshAll()
    let holding = portfolio.holdings.first { $0.symbol.uppercased() == m.symbol }
    print("price=\(m.currentPrice.map { "\($0)" } ?? "nil") prevClose=\(m.previousClose.map { "\($0)" } ?? "nil") sellable=\(m.sellable.map { "\($0)" } ?? "nil") commission%=\(m.commissionPct.map { "\($0)" } ?? "nil") buyingPower=\(portfolio.buyingPower.map { "\($0)" } ?? "nil") holding=\(holding != nil)")

    func show(_ title: String, _ side: OrderSide, sellAll: Bool = false) {
        let c = m.calc(buyingPower: portfolio.buyingPower, holding: holding)
        switch m.buildPayload(side: side, sellAll: sellAll, calc: c) {
        case .success(let p):
            var q = p; q.clientOrderId = "<uuid>"
            let json = (try? JSONEncoder().encode(q)).flatMap { String(data: $0, encoding: .utf8) } ?? "?"
            print("[\(title)] \(json)  | \(p.summary)")
        case .failure(let e): print("[\(title)] ERROR: \(e.message)")
        }
        _ = c
    }

    // 1) 가격 모드: 지정가, 수량 직접 입력
    m.entryMode = .price; m.selectPriceMode(.limit); m.editQuantity("3")
    show("limit buy qty=3", .buy)
    m.editPrice("1.159"); show("limit buy @1.159 (서브페니 내림)", .buy)
    m.editPrice("357.619"); show("limit buy @357.619 (센트 내림)", .buy)
    // 2) 시장가 / 현재가
    m.selectPriceMode(.market); show("market sell qty=3", .sell)
    m.selectPriceMode(.current); show("current-price buy qty=3", .buy)
    // 3) 비율 수량
    m.selectPriceMode(.limit); m.editQuantity(""); m.applyPercent(50)
    show("limit buy 50%", .buy); show("limit sell 50%", .sell)
    m.applyPercent(50) // 해제
    show("no quantity", .buy)
    // 4) 금액 모드
    m.entryMode = .amount; m.amountText = ""; show("amount buy (empty)", .buy)
    m.addAmount(50); m.addAmount(10); show("amount buy $60", .buy)
    show("sell-all", .sell, sellAll: true)
    // 5) 수익률 매도
    m.entryMode = .profit; m.profitRateText = "5"; m.editQuantity("1")
    let c = m.calc(buyingPower: portfolio.buyingPower, holding: holding)
    print("profit 5%: avg=\(holding?.averagePrice.map { "\($0)" } ?? "nil") target=\(c.targetSellPrice.map { "\($0)" } ?? "nil") est=\(c.sellProfit.map { String(format: "%.4f (%.2f%%)", $0.profit, $0.ratePercent) } ?? "nil")")
    show("profit sell", .sell); show("profit buy(거부돼야 함)", .buy)
    exit(0)
}

/// `TossPortfolio --check-book AAPL`: 호가·체결 조회와 호가창 계산(스프레드·체결강도·불균형)을 검증하고 종료.
@MainActor
func runBookCheck(_ symbol: String) async {
    let m = OrderbookModel()
    m.setSymbol(symbol)
    await m.refresh()
    if let e = m.errorMessage { print("FAIL: \(e)"); exit(1) }
    let bids = m.bids.sorted { $0.price > $1.price }, asks = m.asks.sorted { $0.price < $1.price }
    print("levels bids=\(bids.count) asks=\(asks.count) trades=\(m.trades.count)")
    print("best bid=\(bids.first.map { "\($0.price)×\($0.quantity)" } ?? "-") ask=\(asks.first.map { "\($0.price)×\($0.quantity)" } ?? "-")")
    print("spread=\(Micro.spreadText(bids: bids, asks: asks)) flow=\(Micro.tradeFlow(m.trades, bids: bids, asks: asks).text)")
    let c = Micro.classify(m.trades, bids: bids, asks: asks).prefix(5).map { "\($0.price)/\($0.quantity)/\($0.side == .buy ? "B" : $0.side == .sell ? "S" : "-")" }
    print("recent(newest first)=\(c.joined(separator: " "))")
    print("volumeKr: \(Micro.volumeKr(2_197_000)) | \(Micro.volumeKr(9_999)) | \(Micro.volumeKr(30_000)) | \(Micro.volumeKr(0))")
    exit(0)
}

/// `TossPortfolio --check-search 애플`: 종목 인덱스(캐시/배치 조회)와 검색 점수화를 검증하고 종료.
@MainActor
func runSearchCheck(_ query: String) async {
    let idx = StockIndex()
    let t0 = Date()
    await idx.warmUpIfNeeded()
    print("index=\(idx.stocks.count) warm=\(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
    for q in [query, "AAPL", "tes", "ㅁ", "BRK.B", "ZZZZ9"] {
        let r = await idx.search(q, limit: 5)
        print("'\(q)' → \(r.map { "\($0.symbol)(\($0.name))" }.joined(separator: ", "))")
    }
    exit(0)
}

/// `TossPortfolio --check-history`: 누적 주문 조회(실제 API)와 실현 손익 재구성(합성 데이터 검산)을 검증하고 종료.
@MainActor
func runHistoryCheck() async {
    // 1) 실제 API — 기간별 조회와 페이지 커서
    guard case .success(let client) = TossClient.shared else { print("FAIL: 자격증명"); exit(1) }
    for days in [0, 7, 30] {
        do {
            let r = try await client.orders(status: "CLOSED", from: OrderStats.kstDate(daysAgo: days), to: OrderStats.kstDate(daysAgo: 0), limit: 50)
            let filled = r.orders.filter { $0.status == "FILLED" }.count
            print("CLOSED \(days)d: orders=\(r.orders.count) filled=\(filled) hasNext=\(r.hasNext) range=\(OrderStats.kstDate(daysAgo: days))..\(OrderStats.kstDate(daysAgo: 0)) summary=\(OrderStats.summarize(r.orders).count)종목")
        } catch { print("CLOSED \(days)d: FAIL \(error.localizedDescription)") }
    }

    // 2) 합성 데이터 — 평균단가법 검산
    //   시작: 100주 @ $10. 오늘 BUY 50 @ $12 → 평단 (1000+600)/150 = 10.6667, 이후 SELL 60 @ $13 → 실현 (13-10.6667)*60 = 140 (수수료 0%)
    //   현재 보유(체결 반영 후): 90주 @ 10.6667
    func mk(_ id: String, _ buy: Bool, _ q: Double, _ px: Double, _ t: Double) -> OpenOrder {
        return OpenOrder.test(id: id, buy: buy, qty: q, price: px, t: t)
    }
    let orders = [mk("a", true, 50, 12, 1), mk("b", false, 60, 13, 2)]
    let avgNow = (100.0 * 10 + 50 * 12) / 150
    let r0 = OrderStats.dailyPnl(orders, holdings: ["TEST": .init(quantity: 90, averagePrice: avgNow)], commissionPct: 0)
    print("pnl(no fee)=\(String(format: "%.4f", r0.total)) expected=140.0000 rows=\(r0.rows.count) excluded=\(r0.excluded)")
    let r1 = OrderStats.dailyPnl(orders, holdings: ["TEST": .init(quantity: 90, averagePrice: avgNow)], commissionPct: 0.1)
    let fee = (13 + avgNow) * 60 * 0.001
    print("pnl(0.1% fee)=\(String(format: "%.4f", r1.total)) expected=\(String(format: "%.4f", 140 - fee))")
    // 이월 보유 없이 오늘 매수→매도만 있는 경우: 평단 = 매수가
    let r2 = OrderStats.dailyPnl([mk("c", true, 10, 5, 1), mk("d", false, 10, 6, 2)], holdings: [:], commissionPct: 0)
    print("pnl(day trade)=\(String(format: "%.4f", r2.total)) expected=10.0000")
    // 보유 없이 매도만(데이터 불일치) → 제외
    let r3 = OrderStats.dailyPnl([mk("e", false, 10, 6, 1)], holdings: [:], commissionPct: 0)
    print("pnl(orphan sell) rows=\(r3.rows.count) excluded=\(r3.excluded) expected rows=0 excluded=[TEST]")
    exit(0)
}

/// `TossPortfolio --check-context AAPL`: 장 캘린더·세션 해석·종목 경고·지표 계산을 검증하고 종료.
@MainActor
func runContextCheck(_ symbol: String) async {
    guard case .success(let client) = TossClient.shared else { print("FAIL: 자격증명"); exit(1) }
    do {
        let cal = try await client.usMarketCalendar()
        let s = MarketSession.resolve(cal)
        print("calendar today=\(cal.today?.date ?? "-") session=\(s.label) detail=\(s.detail ?? "-") countdown=\(s.countdown ?? "-")")
        // 과거/미래 시점 해석(합성): 휴장·세션 경계 점검
        let prevReg = cal.previousBusinessDay?.regularMarket
        if let st = prevReg?.startTime.flatMap(CandleTime.parse), let en = prevReg?.endTime.flatMap(CandleTime.parse) {
            let mid = Date(timeIntervalSince1970: (st + en) / 2)
            let r = MarketSession.resolve(cal, now: mid)
            print("at prev regular midpoint → \(r.label) (expected 정규장)")
        }
    } catch { print("calendar FAIL: \(error.localizedDescription)") }
    let w = (try? await client.warnings(symbol: symbol)) ?? []
    print("warnings(\(symbol))=\(w)")

    // 지표 검증: 합성 데이터로 볼린저/슈퍼트렌드/매물대 불변식 확인
    let base = (0..<60).map { i -> Candle in
        let p = 100 + Double(i) * 0.5 + (i % 3 == 0 ? 1 : -0.5)
        return Candle(t: Double(i) * 300, label: "", o: p, h: p + 1, l: p - 1, c: p + 0.3, v: 100 + Double(i))
    }
    let bb = Indicators.bollinger(base)
    let ok = bb.allSatisfy { $0.lower < $0.middle && $0.middle < $0.upper }
    print("bollinger n=\(bb.count) (expected \(base.count - 19)) ordered=\(ok)")
    let st = Indicators.supertrend(base)
    print("supertrend n=\(st.count) (expected \(base.count - 9)) lastDir=\(st.last.map { $0.isUp ? "up" : "down" } ?? "-") (uptrend 데이터 → up 기대)")
    if let vp = Indicators.volumeProfile(base, bins: 30) {
        let total = vp.bins.reduce(0) { $0 + $1.up + $1.down }
        let vol = base.reduce(0) { $0 + $1.v }
        print("volumeProfile bins=\(vp.bins.count) totalVolume=\(String(format: "%.1f", total)) expected=\(String(format: "%.1f", vol))")
    }
    // 공백 채우기: 5분봉 사이 2개 누락 → 2개 채워짐, 25봉 이상 공백은 그대로
    let gap = [base[0], Candle(t: 900, label: "", o: 1, h: 1, l: 1, c: 1, v: 1), Candle(t: 900 + 300 * 30, label: "", o: 1, h: 1, l: 1, c: 1, v: 1)]
    let filled = Indicators.fillGaps(gap, intervalSec: 300)
    print("fillGaps in=\(gap.count) out=\(filled.count) expected=5 (2 filled, 큰 공백은 유지)")
    exit(0)
}

/// `TossPortfolio --check-poll AAPL`: 웹과 같은 0.5초 체인으로 최신 봉 갱신을 돌려 응답시간·실패·429 여부를 실측한다.
@MainActor
func runPollCheck(_ symbol: String) async {
    guard case .success(let client) = TossClient.shared else { print("FAIL: 자격증명"); exit(1) }
    for iv in [CandleInterval.m1, .m5, .m15, .m30, .d1] {
        var lat: [Double] = [], fails = 0
        let t0 = Date()
        while Date().timeIntervalSince(t0) < 8 {
            let s = Date()
            if (try? await client.fetchCandles(symbol: symbol, interval: iv, count: 3)) == nil { fails += 1 } else { lat.append(Date().timeIntervalSince(s)) }
            try? await Task.sleep(nanoseconds: UInt64(iv.pollSeconds * 1_000_000_000))
        }
        let avg = lat.isEmpty ? 0 : lat.reduce(0, +) / Double(lat.count)
        let rate = Double(lat.count + fails) / Date().timeIntervalSince(t0)
        print("\(iv.rawValue): polls=\(lat.count + fails) ok=\(lat.count) fail=\(fails) avgLatency=\(String(format: "%.0f", avg * 1000))ms max=\(String(format: "%.0f", (lat.max() ?? 0) * 1000))ms → \(String(format: "%.1f", rate)) polls/s")
    }
    exit(0)
}

/// `TossPortfolio --check-live AAPL 25`: 앱과 같은 조건으로 모든 폴러를 동시에 돌려 갱신 주기·지연·실패·값 변화를 실측한다.
@MainActor
func runLiveCheck(_ symbol: String, seconds: Double) async {
    guard case .success(let client) = TossClient.shared else { print("FAIL: 자격증명"); exit(1) }
    final class Stat { var n = 0, fail = 0, changed = 0, lat = 0.0, maxLat = 0.0, last = "", errs = Set<String>() }
    let names = ["candle5m", "price", "orderbook+trades", "holdings"]
    let stats = Dictionary(uniqueKeysWithValues: names.map { ($0, Stat()) })
    let start = Date()
    func running() -> Bool { Date().timeIntervalSince(start) < seconds }
    func run(_ name: String, every: Double, _ op: @escaping () async throws -> String) async {
        let st = stats[name]!
        while running() {
            let t = Date()
            do {
                let v = try await op()
                let dt = Date().timeIntervalSince(t)
                st.n += 1; st.lat += dt; st.maxLat = max(st.maxLat, dt)
                if v != st.last { st.changed += 1; st.last = v }
            } catch { st.fail += 1; st.errs.insert(String("\(error)".prefix(80))) }
            try? await Task.sleep(nanoseconds: UInt64(every * 1_000_000_000))
        }
    }
    await withTaskGroup(of: Void.self) { g in
        g.addTask { await run("candle5m", every: 0.5) { let r = try await client.fetchCandles(symbol: symbol, interval: .m5, count: 3); return r.candles.last.map { "\($0.t)|\($0.c)|\($0.v)" } ?? "-" } }
        g.addTask { await run("price", every: 0.5) { String(try await client.lastPrice(symbol: symbol) ?? -1) } }
        g.addTask { await run("orderbook+trades", every: 0.5) {
            async let ob = client.orderbook(symbol: symbol); async let tr = client.trades(symbol: symbol)
            let (o, t) = try await (ob, tr)
            return "\(o.bids.first?.price ?? 0)|\(o.asks.first?.price ?? 0)|\(t.first?.price ?? 0)|\(t.count)" } }
        g.addTask { await run("holdings", every: 2) {
            let h = try await client.holdings(); _ = try await client.buyingPower(); _ = try await client.openOrders()
            return h.map { $0.lastPrice?.value.map { "\($0)" } ?? "" }.joined(separator: ",") } }
    }
    let total = Date().timeIntervalSince(start)
    for n in names {
        let s = stats[n]!
        print("\(n): polls=\(s.n) fail=\(s.fail) changed=\(s.changed) avgLat=\(s.n > 0 ? Int(s.lat / Double(s.n) * 1000) : 0)ms maxLat=\(Int(s.maxLat * 1000))ms → \(String(format: "%.2f", Double(s.n + s.fail) / total)) polls/s \(s.errs.isEmpty ? "" : "errors=\(s.errs)")")
    }
    exit(0)
}

/// `TossPortfolio --check-stores AAPL 15`: 앱의 실제 스토어(ChartStore/OrderModel/OrderbookModel)를 폴링시켜 1초마다 게시값을 찍는다.
@MainActor
func runStoreCheck(_ symbol: String, seconds: Double) async {
    let chart = ChartStore(), order = OrderModel(), book = OrderbookModel()
    chart.symbol = symbol.uppercased()
    await chart.reload()
    order.setSymbol(symbol); book.setSymbol(symbol)
    chart.startPolling(); order.start(); book.start()
    // 레이아웃 전환 시뮬레이션: 새 화면 appear(start) 가 옛 화면 disappear(stop) 보다 먼저 오는 순서 — 폴링이 살아 있어야 한다.
    chart.startPolling(); chart.stopPolling()
    order.start(); order.stop()
    book.start(); book.stop()
    var rows: [String] = []
    var changes = (candle: 0, price: 0, book: 0)
    var last = ("", "", "")
    let t0 = Date()
    while Date().timeIntervalSince(t0) < seconds {
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        let c = chart.candles.last.map { "\(Int($0.t))/\($0.c)/\(Int($0.v))" } ?? "-"
        let p = order.currentPrice.map { "\($0)" } ?? "-"
        let b = "\(book.bids.first?.price ?? 0)/\(book.asks.first?.price ?? 0)/\(book.trades.first?.price ?? 0)"
        if c != last.0 { changes.candle += 1 }; if p != last.1 { changes.price += 1 }; if b != last.2 { changes.book += 1 }
        last = (c, p, b)
        rows.append("t+\(Int(Date().timeIntervalSince(t0)))s candle=\(c) price=\(p) book=\(b) err=\(chart.errorMessage ?? "-")")
    }
    rows.forEach { print($0) }
    print("changes over \(Int(seconds))s: candle=\(changes.candle) price=\(changes.price) book=\(changes.book)")
    exit(0)
}

/// `TossPortfolio --check-viewport`: 보기 상태(줌·스크롤) 저장/복원, 초기 맞춤, 스크롤 위치 고정을 합성 캔들로 검증(네트워크 없음).
@MainActor
func runViewportCheck() {
    func synth(_ n: Int, startT: Double = 1_000_000) -> [Candle] {
        (0..<n).map { i in Candle(t: startT + Double(i) * 300, label: "", o: 100, h: 101, l: 99, c: 100.5, v: 10) }
    }
    func mk(_ sym: String, _ iv: CandleInterval = .m5, n: Int = 120) -> ChartStore {
        let s = ChartStore(); s.symbol = sym; s.interval = iv; s.candles = synth(n); return s
    }
    func line(_ ok: Bool, _ msg: String) { print((ok ? "PASS" : "FAIL") + " " + msg) }
    for k in ["viewport.TESTVP:5m", "viewport.TESTVP:1d"] { UserDefaults.standard.removeObject(forKey: k) }

    // 1) 저장된 값이 없으면 초기 맞춤: 봉 120개 → 보이는 칸 180, 오른쪽 여백 60(= 화면의 1/3), 봉이 화면의 2/3 를 차지
    let a = mk("TESTVP"); a.applyInitialViewport()
    line(abs(a.visibleBars - 180) < 1e-9 && abs(a.rightMargin - 60) < 1e-9, "초기 맞춤(120봉) bars=\(a.visibleBars) margin=\(a.rightMargin) (기대 180/60)")
    let defBars = a.visibleBars
    let few = mk("TESTVP", .d1, n: 4); few.applyInitialViewport()
    line(few.visibleBars >= 10, "봉이 적어도 최소 10칸 bars=\(few.visibleBars)")
    let many = mk("TESTVP", .d1, n: 900); many.applyInitialViewport()
    line(many.visibleBars <= 500, "봉이 많아도 최대 500칸 bars=\(many.visibleBars)")

    // 2) 이동·확대 후 저장
    a.zoom(factor: 1.5)
    a.pan(dx: 600, barWidth: 10)   // 과거 쪽으로 60봉
    let savedBars = a.visibleBars, savedMargin = a.rightMargin
    a.flushViewportSave()
    line(savedBars != defBars, "변경됨 bars=\(String(format: "%.1f", savedBars)) margin=\(String(format: "%.1f", savedMargin))")

    // 3) 새 스토어(= 앱 재시작/종목 재진입)에서 같은 종목·봉이면 복원
    let b = mk("TESTVP"); b.applyInitialViewport()
    line(abs(b.visibleBars - savedBars) < 1e-9 && abs(b.rightMargin - savedMargin) < 1e-9, "같은 종목:봉 복원 bars=\(String(format: "%.1f", b.visibleBars)) margin=\(String(format: "%.1f", b.rightMargin))")

    // 3-1) 실시간 근처에서 저장된 보기는 복원할 때 오른쪽 여백을 1/3 로 다시 맞춘다
    UserDefaults.standard.set(Data("{\"visibleBars\":100,\"rightMargin\":5}".utf8), forKey: "viewport.TESTVP:5m")
    let live = mk("TESTVP"); live.applyInitialViewport()
    line(abs(live.visibleBars - 100) < 1e-9 && abs(live.rightMargin - 100.0 / 3) < 1e-9, "실시간 근처 복원 → 여백 1/3 margin=\(String(format: "%.2f", live.rightMargin)) (기대 33.33)")

    // 4) 다른 봉 단위는 별도 저장 — 저장값이 없으므로 초기 맞춤(120봉 → 180)
    let c = mk("TESTVP", .d1); c.applyInitialViewport()
    line(abs(c.visibleBars - 180) < 1e-9, "다른 봉 단위(1d)는 별도 — 초기 맞춤 bars=\(c.visibleBars)")

    // 5) 오염된 저장값은 무시하고 기본값으로 자가 치유
    UserDefaults.standard.set(Data("{\"visibleBars\":1e9,\"rightMargin\":-1e9}".utf8), forKey: "viewport.TESTVP:1d")
    let d = mk("TESTVP", .d1); d.applyInitialViewport()
    line(abs(d.visibleBars - 180) < 1e-9, "비정상 저장값 무시 → 초기 맞춤 bars=\(d.visibleBars)")


    // 6) 스크롤 위치 고정 — 실시간 근처에서는 새 봉을 따라가고(여백 1/3 유지), 과거를 보는 중에는 같은 시간대 유지
    func next(_ s: ChartStore, _ k: Int = 1) -> [Candle] {
        let last = s.candles.last!.t
        return s.candles + (1...k).map { Candle(t: last + Double($0) * 300, label: "", o: 100, h: 101, l: 99, c: 100.5, v: 10) }
    }
    let live2 = mk("TESTVP"); live2.applyInitialViewport()
    let liveMargin0 = live2.rightMargin
    live2.candles = next(live2, 3)
    line(abs(live2.rightMargin - liveMargin0) < 1e-9, "실시간 근처: 새 봉 3개 → 여백 유지 margin=\(live2.rightMargin) (화면이 새 봉을 따라감)")

    let back = mk("TESTVP"); back.applyInitialViewport()
    back.pan(dx: 1000, barWidth: 10)                      // 과거로 100봉
    let marginBack = back.rightMargin
    let edgeIdx0 = Double(back.displayCandles.count - 1) + marginBack
    let edgeT0 = back.displayCandles[Int(edgeIdx0.rounded())].t
    back.candles = next(back, 2)
    let edgeIdx1 = Double(back.displayCandles.count - 1) + back.rightMargin
    let edgeT1 = back.displayCandles[Int(edgeIdx1.rounded())].t
    line(!ChartStore.isNearRealtime(rightMargin: marginBack, visibleBars: back.visibleBars), "과거 보는 중 판정 margin=\(String(format: "%.1f", marginBack))")
    line(edgeT0 == edgeT1, "과거 보는 중: 새 봉 2개 → 오른쪽 가장자리 시각 유지 (여백 \(String(format: "%.1f", marginBack)) → \(String(format: "%.1f", back.rightMargin)))")

    // 과거 봉을 앞에 붙여도(loadOlder) 보던 위치 유지
    let older = (1...50).map { Candle(t: back.candles.first!.t - Double($0) * 300, label: "", o: 100, h: 101, l: 99, c: 100.5, v: 10) }.reversed()
    let m1 = back.rightMargin
    back.candles = Array(older) + back.candles
    line(abs(back.rightMargin - m1) < 1e-9 && back.displayCandles[Int((Double(back.displayCandles.count - 1) + back.rightMargin).rounded())].t == edgeT0,
         "과거 봉 50개를 앞에 붙여도 위치 유지 margin=\(String(format: "%.1f", back.rightMargin))")

    // 옵션 토글(새 봉 없음)은 보기를 건드리지 않는다
    let m2 = back.rightMargin
    back.showBollinger.toggle(); back.showBollinger.toggle()
    line(abs(back.rightMargin - m2) < 1e-9, "지표 토글은 보기에 영향 없음")


    // 7) 매물대는 '보이는' 캔들만으로 계산 — 앞 60봉(가격 ~100)과 뒤 60봉(가격 ~200)이 있을 때 뒤쪽만 보이면 구간도 ~200
    let tw = ChartStore(); tw.symbol = "TESTVP"; tw.interval = .m5
    tw.candles = (0..<120).map { i in
        let base = i < 60 ? 100.0 : 200.0
        return Candle(t: 1_000_000 + Double(i) * 300, label: "", o: base, h: base + 1, l: base - 1, c: base + 0.5, v: 10)
    }
    tw.applyInitialViewport()
    tw.visibleBars = 50; tw.rightMargin = 0   // 마지막 50봉만 보임(인덱스 70…119)
    let g1 = ChartGeometry(size: CGSize(width: 800, height: 500), store: tw)
    if let r = g1.visibleIndexRange, let vp = Indicators.volumeProfile(Array(g1.candles[r]), bins: 30), let full = Indicators.volumeProfile(g1.candles, bins: 30) {
        line(r.lowerBound >= 69 && r.upperBound == 119, "보이는 구간 \(r)")
        line(vp.bins.first!.low >= 198.9 && vp.bins.last!.high <= 201.1, "보이는 구간 매물대 범위 \(String(format: "%.1f", vp.bins.first!.low))…\(String(format: "%.1f", vp.bins.last!.high)) (기대 199…201)")
        line(full.bins.first!.low < 100, "전체 캔들 기준이었다면 \(String(format: "%.1f", full.bins.first!.low))…\(String(format: "%.1f", full.bins.last!.high)) — 과거(100대)가 섞여 웹과 달랐음")
    } else { line(false, "보이는 구간 계산 실패") }
    tw.visibleBars = 50; tw.rightMargin = -60   // 과거로 이동 → 앞쪽(가격 ~100)이 보임
    let g2 = ChartGeometry(size: CGSize(width: 800, height: 500), store: tw)
    if let r = g2.visibleIndexRange, let vp = Indicators.volumeProfile(Array(g2.candles[r]), bins: 30) {
        line(vp.bins.last!.high <= 101.1, "이동하면 매물대가 따라감 \(String(format: "%.1f", vp.bins.first!.low))…\(String(format: "%.1f", vp.bins.last!.high)) (기대 99…101)")
    } else { line(false, "이동 후 계산 실패") }

    for k in ["viewport.TESTVP:5m", "viewport.TESTVP:1d"] { UserDefaults.standard.removeObject(forKey: k) }
    exit(0)
}
