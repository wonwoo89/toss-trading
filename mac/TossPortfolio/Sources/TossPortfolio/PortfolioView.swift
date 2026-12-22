import SwiftUI

struct PortfolioView: View {
    @EnvironmentObject var store: PortfolioStore
    /// true: 데스크톱 2열의 우측 사이드바(고정 폭, 보유 종목만 내부 스크롤). false: 단독 화면(스크롤 + 중앙 정렬).
    var sidebar = false
    @State private var showHidden = false
    @State private var orderToCancel: OpenOrder?

    private var standalone: some View {
        VStack(spacing: 16) {
            if let err = store.errorMessage { ErrorBanner(text: err) }
            SummaryCard()
            HoldingsCard(showHidden: $showHidden, sidebar: false)
            OpenOrdersCard(orderToCancel: $orderToCancel, sidebar: false)
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 20)
        .frame(maxWidth: 560)
        .frame(maxWidth: .infinity)
    }

    var body: some View {
        Group {
            if sidebar {
                // 웹 .portfolio-sidebar: 요약(auto) / 보유 종목(1fr, 내부 스크롤) / 미체결(하단 고정 높이)
                VStack(spacing: 12) {
                    if let err = store.errorMessage { ErrorBanner(text: err) }
                    SummaryCard()
                    HoldingsCard(showHidden: $showHidden, sidebar: true)
                        .frame(maxHeight: .infinity)
                    OpenOrdersCard(orderToCancel: $orderToCancel, sidebar: true)
                }
            } else if RenderMode.offscreen {
                standalone   // 오프스크린 렌더링(검증)은 ScrollView 내용을 못 그린다
            } else {
                ScrollView { standalone }
            }
        }
        // 확인창 없이 즉시 취소
        .onChange(of: orderToCancel?.id) { _, _ in
            guard let order = orderToCancel else { return }
            orderToCancel = nil
            Task { await store.cancel(order) }
        }
    }
}

/// 웹 `.panel` 카드 — 데스크톱(18px 반경)·단독 화면(12px) 공용.
struct Card<Content: View>: View {
    var radius: CGFloat = 12
    var padding: CGFloat = 16
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: radius).fill(Color(nsColor: .controlBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: radius).strokeBorder(Color.primary.opacity(0.08)))
    }
}

private struct ErrorBanner: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: 14))
            .foregroundStyle(Palette.up)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Palette.up.opacity(0.12)))
            .textSelection(.enabled)
    }
}

// MARK: - 요약 (PortfolioStats)

private struct SummaryCard: View {
    @EnvironmentObject var store: PortfolioStore

    var body: some View {
        Card {
            // 폭이 좁으면(사이드바 320pt) 좌우 배치 대신 세로로 쌓는다.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top) { left; Spacer(minLength: 12); right(alignment: .trailing) }
                VStack(alignment: .leading, spacing: 12) { left; right(alignment: .leading) }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var left: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("주문 가능 금액").font(.system(size: 12)).foregroundStyle(.secondary)
            Text(store.buyingPower.map { "$" + $0.formatted(.number.precision(.fractionLength(0...2))) } ?? "—")
                .font(.system(size: 15, weight: .bold)).monospacedDigit()
            Spacer().frame(height: 8)
            Text("총 계좌").font(.system(size: 12)).foregroundStyle(.secondary)
            Text(Fmt.usd(store.totalAccountValue)).font(.system(size: 13)).monospacedDigit()
        }
    }

    private func right(alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 4) {
            Text("총 투자 금액").font(.system(size: 12)).foregroundStyle(.secondary)
            Text(Fmt.usd(store.holdings.isEmpty ? nil : store.totalMarketValue))
                .font(.system(size: 19).weight(.semibold)).monospacedDigit()
            if store.totalProfitLoss != nil {
                Text(Fmt.profitLoss(amount: store.totalProfitLoss, rate: store.totalProfitLossRate))
                    .font(.system(size: 13)).monospacedDigit()
                    .foregroundStyle(Palette.pl(store.totalProfitLoss))
            }
        }
    }
}

// MARK: - 보유 종목

private struct HoldingsCard: View {
    @EnvironmentObject var store: PortfolioStore
    @EnvironmentObject var recents: RecentSearches
    @EnvironmentObject var index: StockIndex
    @Binding var showHidden: Bool
    let sidebar: Bool
    private enum ListTab: String, CaseIterable { case holdings = "보유", recent = "최근" }
    @State private var listTab: ListTab = .holdings

    var body: some View {
        Card(radius: sidebar ? 18 : 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Picker("", selection: $listTab) {
                        ForEach(ListTab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    Spacer()
                    HStack(spacing: 6) {
                        Circle().fill(store.isRefreshing ? Palette.up : Color.secondary.opacity(0.4)).frame(width: 6, height: 6)
                        Text("\(String(format: "%g", PortfolioStore.pollInterval))초마다 갱신").font(.system(size: 12)).foregroundStyle(.secondary)
                        Button { Task { await store.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                            .buttonStyle(.borderless).foregroundStyle(.secondary)
                            .keyboardShortcut("r", modifiers: .command)
                            .help("지금 새로고침 (⌘R)")
                            .disabled(store.isRefreshing)
                    }
                }

                // 사이드바에서는 목록만 내부 스크롤(웹 .portfolio-holdings-list)
                if sidebar && !RenderMode.offscreen {
                    ScrollView { content }.scrollIndicators(.never)
                } else {
                    content
                }
            }
        }
        .frame(maxHeight: sidebar ? .infinity : nil)
        .fixedSize(horizontal: false, vertical: !sidebar)
    }

    @ViewBuilder private var content: some View {
        switch listTab {
        case .holdings: list
        case .recent: recentList
        }
    }

    /// 지금까지 차트로 조회한 종목(최신순). 보유 중이면 수량을 함께 표시.
    private var recentList: some View {
        VStack(alignment: .leading, spacing: 10) {
            if recents.entries.isEmpty {
                Text("조회한 종목이 없습니다.").font(.system(size: 14)).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    ForEach(Array(recents.entries.enumerated()), id: \.element.id) { i, e in
                        if i > 0 { Divider() }
                        RecentRow(entry: e)
                    }
                }
                Button("전체 지우기") { recents.clear() }
                    .buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
            }
        }
        .task(id: recents.entries.count) { await index.resolveMissing(recents.entries.map(\.symbol)) }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 10) {
            if store.holdings.isEmpty {
                Text(store.lastUpdated == nil ? "불러오는 중…" : "보유한 미국 주식이 없습니다.")
                    .font(.system(size: 14)).foregroundStyle(.secondary).padding(.vertical, 8)
            } else {
                if store.visibleHoldings.count > 1 {
                    HStack {
                        Spacer()
                        Picker("", selection: Binding(get: { store.holdingsSort }, set: { store.holdingsSort = $0 })) {
                            ForEach(HoldingsSort.allCases) { Text($0.label).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden().fixedSize().controlSize(.small)
                        .help("보유 종목 정렬")
                    }
                }
                VStack(spacing: 0) {
                    ForEach(Array(store.visibleHoldings.enumerated()), id: \.element.id) { i, h in
                        if i > 0 { Divider() }
                        HoldingRow(holding: h, hidden: false, hotkey: i < 9 ? i + 1 : nil)
                    }
                }
            }

            if !store.hiddenHoldings.isEmpty {
                Button {
                    showHidden.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: showHidden ? "chevron.down" : "chevron.right").font(.system(size: 12))
                        Text("숨긴 종목 \(store.hiddenHoldings.count)개").font(.system(size: 12))
                    }.foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                if showHidden {
                    VStack(spacing: 0) {
                        ForEach(Array(store.hiddenHoldings.enumerated()), id: \.element.id) { i, h in
                            if i > 0 { Divider() }
                            HoldingRow(holding: h, hidden: true, hotkey: nil)
                        }
                    }.opacity(0.6)
                }
            }
        }
    }
}

private struct RecentRow: View {
    @EnvironmentObject var store: PortfolioStore
    @EnvironmentObject var chart: ChartStore
    @EnvironmentObject var nav: Nav
    @EnvironmentObject var recents: RecentSearches
    @EnvironmentObject var index: StockIndex
    let entry: RecentSearch
    @State private var hovering = false
    private var held: Holding? { store.holdings.first { $0.symbol.uppercased() == entry.symbol } }
    private var isActive: Bool { chart.symbol == entry.symbol }
    /// 한글명 우선: 종목 인덱스 → 기록된 이름 → 보유 종목명.
    private var displayName: String? { index.name(for: entry.symbol) ?? entry.name ?? held?.name }

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.symbol).font(.system(size: 15).weight(.semibold))
                if let name = displayName {
                    Text(name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            if let h = held {
                Text("보유 \(Fmt.quantity(h.quantity))주").font(.system(size: 12)).foregroundStyle(.secondary)
            }
            Button { recents.remove(entry.symbol) } label: { Image(systemName: "xmark") }
                .buttonStyle(.plain).foregroundStyle(.secondary).font(.system(size: 11))
                .opacity(hovering ? 1 : 0).allowsHitTesting(hovering)
                .help("목록에서 제거")
        }
        .padding(.vertical, 8).padding(.horizontal, 6)
        .background(RoundedRectangle(cornerRadius: 6).fill(isActive ? Color.accentColor.opacity(0.14) : .clear))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { chart.open(entry.symbol); nav.tab = .chart; nav.sideTab = .order }
    }
}

private struct HoldingRow: View {
    @EnvironmentObject var store: PortfolioStore
    @EnvironmentObject var chart: ChartStore
    @EnvironmentObject var nav: Nav
    let holding: Holding
    let hidden: Bool
    /// ⌥+숫자 단축키와 대응하는 번호 뱃지(상위 9개).
    var hotkey: Int?
    private var isActive: Bool { chart.symbol == holding.symbol.uppercased() }
    @State private var hovering = false
    @State private var flash: Color?
    @State private var lastValue: Double?

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let hotkey {
                        Text("\(hotkey)").font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                            .frame(width: 14, height: 14)
                            .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.10)))
                            .help("Option+\(hotkey) 로 이동")
                    }
                    Text(holding.symbol).font(.system(size: 15).weight(.semibold))
                    Text(holding.name).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1)
                }
                // 둘째 줄의 빈 공간에 둔다 — 종목명·금액과 겹치지 않고, 안 보일 땐 레이아웃을 흔들지 않는다.
                HStack(spacing: 8) {
                    Text("\(Fmt.quantity(holding.quantity))주").font(.system(size: 12)).foregroundStyle(.secondary)
                    Button(hidden ? "표시" : "숨기기") { store.toggleHidden(holding.symbol) }
                        .buttonStyle(.plain).font(.system(size: 12).weight(.medium))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(Color.primary.opacity(0.10)))
                        .opacity(hovering ? 1 : 0)
                        .allowsHitTesting(hovering)
                        .help(hidden ? "자산에 다시 표시" : "자산에서 숨기기")
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(Fmt.usd(holding.marketValue)).font(.system(size: 15)).monospacedDigit()
                Text(Fmt.profitLoss(amount: holding.profitLoss, rate: holding.profitLossRate))
                    .font(.system(size: 12)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
                    .foregroundStyle(Palette.pl(holding.profitLoss))
            }
        }
        .contextMenu {
            Button(hidden ? "자산에 다시 표시" : "자산에서 숨기기") { store.toggleHidden(holding.symbol) }
        }
        .padding(.vertical, 8).padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(flash.map { $0.opacity(0.18) } ?? (isActive ? Color.accentColor.opacity(0.14) : .clear))
        )
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture { chart.open(holding.symbol); nav.tab = .chart; nav.sideTab = .order }   // 종목 클릭 → 차트·주문
        .onChange(of: holding.marketValue) { _, new in
            // 평가금액 변동 시 잠깐 깜빡임 (PortfolioSidebar 의 price-flash)
            defer { lastValue = new }
            guard let prev = lastValue, let new, new != prev else { return }
            flash = new > prev ? Palette.up : Palette.down
            Task { try? await Task.sleep(nanoseconds: 700_000_000); withAnimation { flash = nil } }
        }
        .onAppear { lastValue = holding.marketValue }
    }
}

// MARK: - 미체결 주문

private struct OpenOrdersCard: View {
    @EnvironmentObject var store: PortfolioStore
    @Binding var orderToCancel: OpenOrder?
    let sidebar: Bool
    @State private var showHistory = false

    var body: some View {
        Card(radius: sidebar ? 18 : 12) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("미체결 주문").font(.system(size: 15, weight: .bold))
                    Spacer()
                    Button("주문 내역") { showHistory = true }.buttonStyle(.borderless).font(.system(size: 12))
                }
                if store.openOrders.isEmpty {
                    Text("미체결 주문이 없습니다.").font(.system(size: 14)).foregroundStyle(.secondary)
                } else if sidebar && !RenderMode.offscreen {
                    ScrollView { orders }.scrollIndicators(.never)
                } else {
                    orders
                }
            }
        }
        .sheet(isPresented: $showHistory) { OrderHistoryView() }
        // 웹 grid-template-rows 마지막 행: minmax(120px, min(220px, 30vh))
        .frame(minHeight: sidebar ? 110 : nil, maxHeight: sidebar ? 220 : nil)
        .fixedSize(horizontal: false, vertical: !sidebar || store.openOrders.isEmpty)
    }

    private var orders: some View {
        VStack(spacing: 0) {
                        ForEach(Array(store.openOrders.enumerated()), id: \.element.id) { i, o in
                            if i > 0 { Divider() }
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(o.isBuy ? "매수" : "매도")
                                            .font(.system(size: 12).weight(.bold))
                                            .foregroundStyle(o.isBuy ? Palette.up : Palette.down)
                                        Text(o.symbol).font(.system(size: 15).weight(.semibold))
                                    }
                                    Text("\(o.orderType == "MARKET" ? "시장가" : "지정가") · \(o.status)")
                                        .font(.system(size: 12)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("\(o.quantity.map(Fmt.quantity) ?? "—")주 @ \(Fmt.price(o.price))")
                                        .font(.system(size: 14)).monospacedDigit()
                                    if let d = o.orderedAt {
                                        Text(d.formatted(date: .omitted, time: .standard)).font(.system(size: 12)).foregroundStyle(.secondary)
                                    }
                                }
                                Button("취소") { orderToCancel = o }
                                    .disabled(store.cancellingOrderId == o.orderId)
                                    .controlSize(.small)
                            }
                            .padding(.vertical, 8)
                        }
        }
    }
}
