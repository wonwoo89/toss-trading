import Foundation
import SwiftUI

enum PriceMode: String { case limit, current, market
    var label: String { switch self { case .limit: return "지정가"; case .current: return "현재가"; case .market: return "시장가" } } }
enum EntryMode: String { case price, profit, amount }

struct Toast: Identifiable { let id = UUID(); let text: String; let isError: Bool }
struct PendingOrder: Identifiable { let id = UUID(); let payload: OrderPayload }

/// 주문폼에서 파생되는 값 — OrderForm.tsx 의 useMemo 들을 한 곳에 모은 순수 계산 결과.
struct OrderCalc {
    var effectiveQuantity: Double?
    var manualPrice: Double?
    var effectiveBuyPrice: Double?
    var maxBuyQty: Double?
    var sellable: Double?
    var buyQtyForPercent: Double?
    var sellQtyForPercent: Double?
    var buyDisplayQty: Double?
    var sellDisplayQty: Double?
    var profitRate: Double?
    var targetSellPrice: Double?
    var effectiveOrderPrice: Double?
    var buyEstimatedAmount: Double?
    var sellEstimatedAmount: Double?
    var sellProfit: TakeProfit.Estimate?
    var projectedBuyAvg: Double?
    var breakEvenHint: String?
    var showPercentButtons: Bool
}

@MainActor
final class OrderModel: ObservableObject {
    static let percents = [1, 10, 25, 50, 100]
    static let profitRates: [Double] = [1, 3, 5, 10, 20]
    private static let defaultCommissionPct = 0.015

    // 시세·계좌 보조 데이터
    @Published var symbol = ""
    @Published var currentPrice: Double?
    @Published var previousClose: Double?
    @Published var sellable: Double?
    @Published var commissionPct: Double?

    // 폼 상태 (가격 모드/주문 방식/비율/수익률은 영속)
    @Published var priceMode: PriceMode { didSet { UserDefaults.standard.set(priceMode.rawValue, forKey: "order.priceMode") } }
    @Published var entryMode: EntryMode {
        didSet {
            UserDefaults.standard.set(entryMode.rawValue, forKey: "order.entryMode")
            if entryMode == .amount { percent = nil }   // 금액 주문에서는 % 의미 없음
        }
    }
    @Published var percent: Int? { didSet { UserDefaults.standard.set(percent ?? -1, forKey: "order.percent") } }
    @Published var profitRateText: String { didSet { UserDefaults.standard.set(profitRateText, forKey: "order.profitRate") } }
    @Published var priceText = ""
    @Published var quantityText = ""
    @Published var amountText = ""

    @Published var submitting = false
    @Published var cancelingAll = false
    @Published var toast: Toast?
    @Published var pending: PendingOrder?

    private var limitManual = false
    private var client: TossClient?
    private var pollTask: Task<Void, Never>?
    private var generation = 0

    init() {
        let d = UserDefaults.standard
        priceMode = PriceMode(rawValue: d.string(forKey: "order.priceMode") ?? "") ?? .limit
        entryMode = EntryMode(rawValue: d.string(forKey: "order.entryMode") ?? "") ?? .price
        let p = d.object(forKey: "order.percent") as? Int ?? -1
        percent = p > 0 ? p : nil
        profitRateText = d.string(forKey: "order.profitRate") ?? "5"
        if case .success(let c) = TossClient.shared { client = c }
    }

    // MARK: Symbol / quote

    func setSymbol(_ s: String) {
        let sym = s.uppercased()
        guard sym != symbol else { return }
        symbol = sym
        generation += 1
        currentPrice = nil; previousClose = nil; sellable = nil
        quantityText = ""; priceText = ""; amountText = ""
        limitManual = false
        let p = UserDefaults.standard.object(forKey: "order.percent") as? Int ?? -1
        percent = (entryMode != .amount && p > 0) ? p : nil
        guard !sym.isEmpty else { return }
        Task { await refreshAll() }
    }

    // 시작/중지는 참조 카운트 — 레이아웃 전환 중 appear/disappear 순서가 뒤바뀌어도 폴링이 꺼지지 않게.
    private var pollRefs = 0
    private var kickObserver: NSObjectProtocol?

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
        // 현재가는 웹 시세 폴링(500ms)과 동일하게, 매도 가능 수량은 TRADE_POLL_MS(15초)마다.
        pollTask = Task { [weak self] in
            var tick = 0
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                tick += 1
                await self?.refreshPrice()
                if tick % 30 == 0 { await self?.refreshSellable() }
            }
        }
    }

    func refreshAll() async {
        await refreshQuote()
        await loadPreviousClose()
        if commissionPct == nil, let client { commissionPct = try? await client.usCommissionRatePercent() }
    }

    func refreshQuote() async {
        await refreshPrice()
        await refreshSellable()
    }

    func refreshPrice() async {
        guard let client, !symbol.isEmpty else { return }
        let gen = generation, sym = symbol
        if let p = try? await client.lastPrice(symbol: sym), gen == generation {
            currentPrice = p
            if priceMode == .current || (priceMode == .limit && !limitManual) { priceText = Tick.plain(p) }
        }
    }

    func refreshSellable() async {
        guard let client, !symbol.isEmpty else { return }
        let gen = generation, sym = symbol
        if let q = try? await client.sellableQuantity(symbol: sym), gen == generation { sellable = q }
    }

    private func loadPreviousClose() async {
        guard let client, !symbol.isEmpty else { return }
        let gen = generation, sym = symbol
        if let r = try? await client.fetchCandles(symbol: sym, interval: .d1, count: 3), gen == generation {
            previousClose = PreviousClose.resolve(r.candles)
        }
    }

    // MARK: 입력 조작

    func selectPriceMode(_ mode: PriceMode) {
        priceMode = mode
        limitManual = false
        switch mode {
        case .market: priceText = ""
        case .current, .limit: if let p = currentPrice { priceText = Tick.plain(p) }
        }
    }

    /// 호가창의 가격 탭 → 지정가 모드로 전환 + 해당 가격 입력(빠른 지정가 주문).
    func selectLimitPrice(_ price: Double) {
        guard price.isFinite, price > 0 else { return }
        priceMode = .limit
        limitManual = true
        priceText = Tick.inputString(price)
    }

    func editPrice(_ text: String) { limitManual = true; priceText = text }

    /// 가격 ± 한 틱 — 지정가 모드로 전환.
    func stepPrice(_ dir: Double) {
        guard let base = Double(priceText).flatMap({ $0 != 0 ? $0 : nil }) ?? currentPrice, base > 0 else { return }
        let next = base + dir * Tick.size(base)
        guard next > 0 else { return }
        if priceMode != .limit { priceMode = .limit }
        limitManual = true
        priceText = Tick.inputString(next)
    }

    func applyPercent(_ p: Int) {
        percent = (percent == p) ? nil : p
        if percent != nil { quantityText = "" }   // 비율 우선
    }

    func editQuantity(_ text: String) {
        quantityText = text
        if !text.trimmingCharacters(in: .whitespaces).isEmpty { percent = nil }   // 직접 입력 우선
    }

    func stepQuantity(_ delta: Double) {
        let base = Double(quantityText).flatMap { $0 > 0 ? $0 : nil } ?? 0
        let next = ((base + delta) * 10000).rounded() / 10000
        if next <= 0 { quantityText = ""; return }
        quantityText = Tick.plain(next)
        percent = nil
    }

    func stepProfitRate(_ dir: Double) {
        let base = Double(profitRateText).flatMap { $0 > 0 ? $0 : nil } ?? 0
        let next = ((base + dir * 0.5) * 100).rounded() / 100
        profitRateText = next <= 0 ? "" : Tick.plain(next)
    }

    func addAmount(_ usd: Double) {
        let cur = Double(amountText) ?? 0
        amountText = Tick.plain(((cur + usd) * 100).rounded() / 100)
    }

    // MARK: 파생 계산

    func calc(buyingPower: Double?, holding: Holding?) -> OrderCalc {
        let qtyInput = Double(quantityText).flatMap { $0 > 0 ? $0 : nil }
        let typedPrice = Double(priceText).flatMap { $0 != 0 ? $0 : nil }
        let manual = priceMode == .limit ? (typedPrice ?? currentPrice) : currentPrice
        let effBuy = entryMode == .profit ? currentPrice : manual

        var maxBuy: Double?
        if let bp = buyingPower, bp > 0, let px = effBuy, px > 0 { maxBuy = (bp / px).rounded(.down) }

        // 서버 스냅샷이 0/없음이면 보유 수량으로 폴백(useSymbolTrading.effectiveSellableQuantity)
        let effSellable: Double? = (sellable ?? 0) > 0 ? sellable : holding?.quantity

        func fromPercent(_ avail: Double, _ p: Int) -> Double { p >= 100 ? avail.rounded(.down) : (avail * Double(p) / 100).rounded(.down) }
        var buyPct: Double?
        if let p = percent, let mb = maxBuy, mb > 0 { let q = fromPercent(mb, p); buyPct = q > 0 ? q : nil }
        var sellPct: Double?
        if let p = percent, let s = effSellable?.rounded(.down), s > 0 { let q = fromPercent(s, p); sellPct = q > 0 ? q : nil }

        let rate = Double(profitRateText).flatMap { $0 > 0 ? $0 : nil }
        let avg = holding?.averagePrice
        var target: Double?
        if entryMode == .profit, let avg, avg > 0, let rate {
            let qty = sellPct ?? qtyInput ?? effSellable ?? holding?.quantity ?? 1
            if qty > 0 {
                target = TakeProfit.sellPrice(avg: avg, qty: qty, targetPct: rate, cost: CostContext(holding), commissionPct: commissionPct)
            }
        }
        let effOrder = entryMode == .profit ? target : manual
        let isAmount = entryMode == .amount

        var buyEst: Double?
        if !isAmount, let px = effBuy, px > 0, let q = buyPct ?? qtyInput { buyEst = q * px }
        var sellEst: Double?
        if !isAmount, let px = effOrder, px > 0, let q = sellPct ?? qtyInput { sellEst = q * px }
        var profit: TakeProfit.Estimate?
        if !isAmount, let q = sellPct ?? qtyInput, q > 0, let avg, avg > 0, let px = effOrder, px.isFinite, px > 0 {
            profit = TakeProfit.estimate(avg: avg, qty: q, sellPrice: px, cost: CostContext(holding), reference: currentPrice, commissionPct: commissionPct)
        }
        var projected: Double?
        if let hq = holding?.quantity, hq > 0, let avg, avg > 0, let q = buyPct ?? qtyInput, q > 0, let px = effBuy, px > 0 {
            projected = (hq * avg + q * px) / (hq + q)
        }
        var hint: String?
        if let px = effBuy, px > 0 {
            hint = TakeProfit.buyBreakEvenHint(buyPrice: px, commissionPct: commissionPct ?? Self.defaultCommissionPct)
        }

        return OrderCalc(
            effectiveQuantity: qtyInput, manualPrice: manual, effectiveBuyPrice: effBuy, maxBuyQty: maxBuy,
            sellable: effSellable, buyQtyForPercent: buyPct, sellQtyForPercent: sellPct,
            buyDisplayQty: buyPct ?? qtyInput, sellDisplayQty: sellPct ?? qtyInput,
            profitRate: rate, targetSellPrice: target, effectiveOrderPrice: effOrder,
            buyEstimatedAmount: buyEst, sellEstimatedAmount: sellEst, sellProfit: profit,
            projectedBuyAvg: projected, breakEvenHint: hint,
            showPercentButtons: (maxBuy ?? 0) > 0 || (effSellable ?? 0) > 0
        )
    }

    // MARK: 주문 생성 (handleSubmit 포팅)

    /// 검증 후 확인 대기 상태(pending)로 둔다. 실제 접수는 `submit` — 확인창에서 사용자가 승인해야 한다.
    func request(side: OrderSide, sellAll: Bool = false, calc: OrderCalc) {
        if submitting { return }
        switch buildPayload(side: side, sellAll: sellAll, calc: calc) {
        case .success(let p): pending = PendingOrder(payload: p)
        case .failure(let e): showToast(e.message, isError: true)
        }
    }

    struct BuildError: Error { let message: String }

    func buildPayload(side: OrderSide, sellAll: Bool, calc: OrderCalc) -> Result<OrderPayload, BuildError> {
        var p = OrderPayload(clientOrderId: UUID().uuidString, symbol: symbol.uppercased(), side: side, orderType: .limit)
        let pendingQty = side == .buy ? calc.buyQtyForPercent : calc.sellQtyForPercent

        switch entryMode {
        case .profit:
            guard side == .sell else { return .failure(.init(message: "수익률 주문은 매도 전용입니다.")) }
            guard let target = calc.targetSellPrice else { return .failure(.init(message: "보유 평단이 없거나 목표 수익률이 올바르지 않습니다.")) }
            guard let q = pendingQty ?? calc.effectiveQuantity, q > 0 else { return .failure(.init(message: "수량을 입력하거나 비율(%)을 선택해 주세요.")) }
            p.side = .sell; p.quantity = q; p.orderType = .limit; p.price = target
        case .amount:
            if sellAll {
                guard let q = calc.sellable, q > 0 else { return .failure(.init(message: "매도할 보유 수량이 없습니다.")) }
                p.side = .sell; p.quantity = q; p.orderType = .market   // 시장가라 소수점 전량 매도 허용
            } else {
                guard let a = Double(amountText), a > 0 else { return .failure(.init(message: "주문 금액을 입력해 주세요.")) }
                p.orderAmount = a; p.orderType = .market
            }
        case .price:
            guard let q = pendingQty ?? calc.effectiveQuantity, q > 0 else { return .failure(.init(message: "수량을 입력하거나 비율(%)을 선택해 주세요.")) }
            p.quantity = q
            switch priceMode {
            case .market: p.orderType = .market
            case .current:
                guard let cp = currentPrice else { return .failure(.init(message: "현재가를 불러오지 못했습니다.")) }
                p.orderType = .limit; p.price = Tick.floor(cp)
            case .limit:
                guard let px = Double(priceText).flatMap({ $0 != 0 ? $0 : nil }) ?? currentPrice, px > 0 else {
                    return .failure(.init(message: "지정가를 입력해 주세요."))
                }
                p.orderType = .limit; p.price = Tick.floor(px)
            }
        }
        return .success(p)
    }

    func submit(_ order: PendingOrder, portfolio: PortfolioStore, chart: ChartStore, events: OrderEvents) async {
        guard let client, !submitting else { return }
        submitting = true
        defer { submitting = false }
        do {
            let orderId = try await client.createOrder(order.payload)
            events.trackLocal(orderId: orderId, summary: order.payload.summary)   // 즉시 체결/취소도 알림
            showToast("\(order.payload.summary) 주문이 접수되었습니다.", isError: false)
            await portfolio.refresh()
            await chart.refreshNow()
            await refreshQuote()
        } catch {
            showToast(error.localizedDescription, isError: true)
        }
    }

    /// 차트에서 주문선을 끌어 지정가 정정 — 기존 주문 취소 후 같은 수량으로 재주문(웹 StockPage.reviseOrder).
    func revise(_ line: ChartOrderLine, newPrice: Double, portfolio: PortfolioStore, chart: ChartStore, events: OrderEvents) async {
        guard let client, !submitting, let qty = line.quantity, qty > 0 else { return }
        let price = Tick.floor(newPrice)
        guard price.isFinite, price > 0 else { return }
        submitting = true
        defer { submitting = false }
        do {
            try await client.cancelOrder(line.id)
        } catch {
            showToast("정정 실패(기존 주문 취소 불가): \(error.localizedDescription)", isError: true)
            await portfolio.refresh()
            return
        }
        do {
            let p = OrderPayload(clientOrderId: UUID().uuidString, symbol: symbol.uppercased(), side: line.isBuy ? .buy : .sell,
                                 orderType: .limit, quantity: qty, orderAmount: nil, price: price)
            let id = try await client.createOrder(p)
            events.trackLocal(orderId: id, summary: p.summary)
            showToast("지정가를 \(Fmt.price(price))(으)로 정정했습니다.", isError: false)
        } catch {
            // 취소는 이미 처리됨 — 사용자가 알아야 한다
            showToast("기존 주문은 취소됐지만 재주문에 실패했습니다: \(error.localizedDescription)", isError: true)
        }
        await portfolio.refresh()
        await chart.refreshNow()
    }

    /// 이 종목의 미체결 전체 취소(매수·매도 불문).
    func cancelAll(portfolio: PortfolioStore) async {
        guard let client, !cancelingAll else { return }
        let targets = portfolio.openOrders.filter { $0.symbol.uppercased() == symbol }
        guard !targets.isEmpty else { showToast("취소할 주문이 없습니다.", isError: false); return }
        cancelingAll = true
        defer { cancelingAll = false }
        var ok = 0
        for o in targets { if (try? await client.cancelOrder(o.orderId)) != nil { ok += 1 } }
        await portfolio.refresh()
        let failed = targets.count - ok
        showToast(failed > 0 ? "\(failed)건 취소 실패 (\(ok)건 성공)" : "미체결 \(ok)건을 취소했습니다.", isError: failed > 0)
    }

    func showToast(_ text: String, isError: Bool) {
        let t = Toast(text: text, isError: isError)
        toast = t
        Task { try? await Task.sleep(nanoseconds: 5_000_000_000); if toast?.id == t.id { toast = nil } }
    }
}

extension Tick {
    /// 입력칸 초기값용 원문 표기 — 최대 6자리, 불필요한 0 제거(String(currentPrice) 와 동일한 느낌).
    static func plain(_ v: Double) -> String {
        var s = String(format: "%.6f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s
    }
}
