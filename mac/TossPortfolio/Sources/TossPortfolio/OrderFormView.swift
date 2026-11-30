import SwiftUI

// MARK: - 작은 공용 컨트롤

private struct SegOption<ID: Hashable> {
    let id: ID
    let label: String
    var disabled = false
}

/// 웹 SegmentedControl — 선택 해제(nil)·항목별 비활성을 지원하는 커스텀 세그먼트.
private struct Seg<ID: Hashable>: View {
    let options: [SegOption<ID>]
    let selection: ID?
    let onSelect: (ID) -> Void

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { i in
                let o = options[i]
                let on = o.id == selection
                Button { onSelect(o.id) } label: {
                    Text(o.label)
                        .font(.system(size: 12).weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 6).fill(on ? Color.primary.opacity(0.16) : .clear))
                        .foregroundStyle(on ? Color.primary : Color.secondary)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(o.disabled)
                .opacity(o.disabled ? 0.4 : 1)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
    }
}

/// 숫자·소수점 1개만 허용하는 입력칸(웹 sanitizeDecimalInput).
private struct NumField: View {
    let placeholder: String
    let text: String
    var prefix: String?
    var disabled = false
    let onChange: (String) -> Void

    var body: some View {
        HStack(spacing: 4) {
            if let prefix { Text(prefix).foregroundStyle(.secondary) }
            TextField(placeholder, text: Binding(get: { text }, set: { onChange(Self.sanitize($0)) }))
                .textFieldStyle(.plain)
                .monospacedDigit()
                .disabled(disabled)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(disabled ? 0.03 : 0.07)))
        .opacity(disabled ? 0.6 : 1)
    }

    static func sanitize(_ raw: String) -> String {
        var s = raw.filter { $0.isNumber || $0 == "." }
        if let dot = s.firstIndex(of: ".") {
            let head = s[...dot], tail = s[s.index(after: dot)...].filter { $0 != "." }
            s = String(head) + tail
        }
        return s
    }
}

private struct StepButton: View {
    let symbol: String
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(symbol).font(.system(size: 15).weight(.medium)).frame(width: 34, height: 32)
                .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07)))
        }
        .buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.4 : 1)
    }
}

private struct SectionTitle: View {
    let text: String
    init(_ t: String) { text = t }
    var body: some View { Text(text).font(.system(size: 12).weight(.semibold)).foregroundStyle(.secondary) }
}

/// 매수(빨강)/매도(파랑) 실행 버튼.
private struct TradeButton: View {
    let title: String
    let color: Color
    var badge: String?
    var disabled = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 15).weight(.semibold))
                if let badge { Text(badge).font(.system(size: 12).weight(.bold)).padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Capsule().fill(.white.opacity(0.22))) }
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 10).fill(color))
        }
        .buttonStyle(.plain).disabled(disabled).opacity(disabled ? 0.45 : 1)
    }
}

// MARK: - 주문폼

struct OrderFormView: View {
    @EnvironmentObject var m: OrderModel
    @EnvironmentObject var portfolio: PortfolioStore
    @EnvironmentObject var chart: ChartStore
    @EnvironmentObject var events: OrderEvents
    @State private var confirmCancelAll = false

    private var holding: Holding? { portfolio.holdings.first { $0.symbol.uppercased() == m.symbol } }
    private var openOrderCount: Int { portfolio.openOrders.filter { $0.symbol.uppercased() == m.symbol }.count }

    var body: some View {
        let c = m.calc(buyingPower: portfolio.buyingPower, holding: holding)
        Card(radius: 18, padding: 14) {
            if m.symbol.isEmpty {
                Text("종목을 선택하면 주문할 수 있어요.").font(.system(size: 14)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 12) {
                    if RenderMode.offscreen {
                        form(c).frame(maxHeight: .infinity, alignment: .top)   // 오프스크린 렌더링(검증)은 ScrollView 내용을 못 그린다
                    } else {
                        ScrollView { form(c).padding(.bottom, 4) }.scrollIndicators(.never)
                    }
                    submitBlock(c)
                }
            }
        }
        .onAppear { m.setSymbol(chart.symbol); m.start() }
        .onDisappear { m.stop() }
        .onChange(of: chart.symbol) { _, s in m.setSymbol(s) }
        // 실제 돈이 오가는 주문 — 웹과 달리 접수 전에 한 번 더 확인한다.
        .alert("주문 확인", isPresented: Binding(get: { m.pending != nil }, set: { if !$0 { m.pending = nil } }), presenting: m.pending) { p in
            Button("\(p.payload.side.label) 주문 접수", role: p.payload.side == .sell ? .destructive : nil) {
                Task { await m.submit(p, portfolio: portfolio, chart: chart, events: events) }
            }
            Button("취소", role: .cancel) {}
        } message: { p in
            Text("\(p.payload.summary)\n실제 주문이 접수됩니다.")
        }
        .confirmationDialog("이 종목의 미체결 주문 \(openOrderCount)건을 모두 취소할까요?", isPresented: $confirmCancelAll) {
            Button("모두 취소", role: .destructive) { Task { await m.cancelAll(portfolio: portfolio) } }
            Button("닫기", role: .cancel) {}
        }
    }

    // MARK: 입력 영역

    @ViewBuilder
    private func form(_ c: OrderCalc) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let t = m.toast {
                Label(t.text, systemImage: t.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 14))
                    .foregroundStyle(t.isError ? Palette.up : Color.green)
                    .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).fill((t.isError ? Palette.up : Color.green).opacity(0.12)))
                    .textSelection(.enabled)
            }
            topline

            switch m.entryMode {
            case .amount: amountSection
            case .profit: profitSection(c); quantitySection(c)
            case .price: priceSection; quantitySection(c)
            }
        }
    }

    /// 시세(좌) + 보유 요약(우)
    private var topline: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text(m.currentPrice.map(Fmt.price) ?? "—").font(.system(size: 17).weight(.bold)).monospacedDigit()
                if let cp = m.currentPrice, let pc = m.previousClose, pc > 0 {
                    let diff = cp - pc
                    Text("\(Fmt.signedPrice(diff)) (\(Fmt.signedPercent(rate: diff / pc * 100, amount: diff) ?? ""))")
                        .font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.pl(diff))
                } else {
                    Text("—").font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
            Spacer()
            if let h = holding, h.quantity > 0 {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("보유 \(Fmt.quantity(h.quantity)) · 평단 \(Fmt.price(h.averagePrice))").font(.system(size: 12)).foregroundStyle(.secondary)
                    Text(Fmt.usd(h.marketValue)).font(.system(size: 12).monospacedDigit())
                    Text(Fmt.profitLoss(amount: h.profitLoss, rate: h.profitLossRate)).font(.system(size: 12).monospacedDigit())
                        .foregroundStyle(Palette.pl(h.profitLoss))
                }
            }
        }
    }

    private var entrySelector: some View {
        Seg(options: [
            SegOption(id: EntryMode.price, label: "가격"),
            SegOption(id: EntryMode.profit, label: "수익률", disabled: !((holding?.averagePrice ?? 0) > 0)),   // 미보유면 수익률 매도 불가
            SegOption(id: EntryMode.amount, label: "금액"),
        ], selection: m.entryMode) { m.entryMode = $0 }
        .frame(width: 150)
    }

    private func header(_ title: String) -> some View {
        HStack { Text(title).font(.system(size: 14)); Spacer(); entrySelector }
    }

    // 가격 모드
    private var priceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("가격")
            HStack(spacing: 6) {
                NumField(placeholder: m.priceMode == .market ? "시장가" : (m.currentPrice.map(Tick.plain) ?? "0.00"),
                         text: m.priceText, disabled: m.priceMode != .limit) { m.editPrice($0) }
                StepButton(symbol: "−", disabled: m.priceMode == .market) { m.stepPrice(-1) }
                StepButton(symbol: "＋", disabled: m.priceMode == .market) { m.stepPrice(1) }
            }
            Seg(options: [
                SegOption(id: PriceMode.limit, label: "지정가"),
                SegOption(id: PriceMode.current, label: "현재가", disabled: m.currentPrice == nil),
                SegOption(id: PriceMode.market, label: "시장가"),
            ], selection: m.priceMode) { m.selectPriceMode($0) }
        }
    }

    // 수익률(매도 전용) 모드
    private func profitSection(_ c: OrderCalc) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            header("목표 수익률 (%)")
            HStack(spacing: 6) {
                NumField(placeholder: "평단 대비 %", text: m.profitRateText) { m.profitRateText = $0 }
                StepButton(symbol: "−") { m.stepProfitRate(-1) }
                StepButton(symbol: "＋") { m.stepProfitRate(1) }
            }
            Seg(options: OrderModel.profitRates.map { SegOption(id: $0, label: "\(Int($0))%") },
                selection: c.profitRate.flatMap { OrderModel.profitRates.contains($0) ? $0 : nil }) { m.profitRateText = Tick.plain($0) }
            Group {
                if let avg = holding?.averagePrice, avg > 0 {
                    if let t = c.targetSellPrice, let r = c.profitRate {
                        Text("평단 \(Fmt.price(avg)) + 실수익 \(Tick.plain(r))% (수수료·세금 반영) → 지정가 **\(Fmt.price(t))** 매도")
                    } else { Text("목표 수익률을 입력해 주세요.") }
                } else { Text("보유 종목이 아니어서 평단 기준 수익률 매도를 사용할 수 없어요.") }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    // 금액(시장가) 모드
    private var amountSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            header("주문 금액 (USD)")
            NumField(placeholder: "0", text: m.amountText, prefix: "$") { m.amountText = $0 }
            HStack(spacing: 6) {
                ForEach([10.0, 50, 100, 500], id: \.self) { usd in
                    Button("+$\(Int(usd))") { m.addAmount(usd) }.buttonStyle(.bordered).controlSize(.small)
                }
                Button("초기화") { m.amountText = "" }.buttonStyle(.borderless).controlSize(.small).disabled(m.amountText.isEmpty)
            }
            Text("금액 주문은 시장가로 체결됩니다. **금액 매도**는 입력 금액만큼(분할), **전액 매도**는 보유 전량을 매도합니다.")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        }
    }

    // 수량 (가격/수익률 모드 공통: 직접 입력 + 비율)
    private func quantitySection(_ c: OrderCalc) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("수량")
            HStack(spacing: 6) {
                NumField(placeholder: m.percent.map { "비율 \($0)% 적용중" } ?? "수량 직접 입력", text: m.quantityText) { m.editQuantity($0) }
                StepButton(symbol: "−") { m.stepQuantity(-1) }
                StepButton(symbol: "＋") { m.stepQuantity(1) }
            }
            if c.showPercentButtons {
                Seg(options: OrderModel.percents.map { SegOption(id: $0, label: "\($0)%") }, selection: m.percent) { m.applyPercent($0) }
            }
        }
    }

    // MARK: 힌트 + 실행 버튼 (하단 고정)

    private func submitBlock(_ c: OrderCalc) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                // 매수 가능·손익분기
                HStack(spacing: 6) {
                    Text("매수 가능: " + (c.maxBuyQty.map { Fmt.quantity($0) + "주" } ?? (portfolio.buyingPower != nil || m.currentPrice != nil ? "—" : "불러오는 중...")))
                    if let h = c.breakEvenHint { Text("·"); Text(h) }
                }
                // 매도 가능 + 미체결 전체 취소
                HStack(spacing: 8) {
                    Text("매도 가능: " + ((c.sellable ?? 0) > 0 ? "\(Fmt.quantity(c.sellable!))주" : (c.sellable != nil || m.sellable != nil ? "0주" : "—")))
                    if openOrderCount > 0 {
                        Button(m.cancelingAll ? "취소 중…" : "미체결 \(openOrderCount)건 취소") { confirmCancelAll = true }
                            .buttonStyle(.borderless).foregroundStyle(Palette.up).disabled(m.cancelingAll)
                    }
                }
            }
            .font(.system(size: 12)).foregroundStyle(.secondary)

            if m.entryMode == .price {
                estimateLine("예상 매수", qty: c.buyDisplayQty, amount: c.buyEstimatedAmount, color: Palette.up) {
                    if let a = c.projectedBuyAvg { Text("→ 평단 \(Fmt.price(a))").foregroundStyle(.secondary) }
                }
                estimateLine("예상 매도", qty: c.sellDisplayQty, amount: c.sellEstimatedAmount, color: Palette.down) { profitText(c) }
            } else if m.entryMode == .profit {
                estimateLine("예상 매도", qty: c.sellDisplayQty, amount: c.sellEstimatedAmount, color: Palette.down) { profitText(c) }
            }

            actions(c)
        }
    }

    @ViewBuilder
    private func profitText(_ c: OrderCalc) -> some View {
        if let e = c.sellProfit {
            Text("\(e.profit >= 0 ? "+" : "−")\(Fmt.usd(abs(e.profit))) (\(e.ratePercent >= 0 ? "+" : "−")\(String(format: "%.2f", abs(e.ratePercent)))%)")
                .foregroundStyle(Palette.pl(e.profit))
        }
    }

    private func estimateLine<Extra: View>(_ label: String, qty: Double?, amount: Double?, color: Color, @ViewBuilder extra: () -> Extra) -> some View {
        HStack(spacing: 6) {
            Text(label).foregroundStyle(.secondary)
            Text(qty.map { "\(Fmt.quantity($0))주" + (amount.map { " · \(Fmt.usd($0))" } ?? "") } ?? "—")
                .fontWeight(.semibold).foregroundStyle(color)
            extra()
        }
        .font(.system(size: 14).monospacedDigit())
    }

    @ViewBuilder
    private func actions(_ c: OrderCalc) -> some View {
        let badge: String? = (m.entryMode != .amount && m.quantityText.isEmpty) ? m.percent.map { "\($0)%" } : nil
        switch m.entryMode {
        case .profit:
            TradeButton(
                title: "수익률 매도" + (c.targetSellPrice.map { " (\(Fmt.price($0)))" } ?? ""),
                color: Palette.down, badge: badge, disabled: m.submitting || c.targetSellPrice == nil
            ) { m.request(side: .sell, calc: c) }
        case .price:
            HStack(spacing: 8) {
                TradeButton(title: "직접 매수", color: Palette.up, badge: badge, disabled: m.submitting) { m.request(side: .buy, calc: c) }
                TradeButton(title: "직접 매도", color: Palette.down, badge: badge, disabled: m.submitting) { m.request(side: .sell, calc: c) }
            }
        case .amount:
            HStack(spacing: 8) {
                TradeButton(title: "금액 매수", color: Palette.up, disabled: m.submitting) { m.request(side: .buy, calc: c) }
                TradeButton(title: "금액 매도", color: Palette.down, disabled: m.submitting) { m.request(side: .sell, calc: c) }
            }
            let all = (c.sellable ?? 0) > 0
            TradeButton(title: "전액 매도" + (all ? " (\(Fmt.quantity(c.sellable!))주)" : ""), color: Palette.down, disabled: m.submitting || !all) {
                m.request(side: .sell, sellAll: true, calc: c)
            }
        }
    }
}
