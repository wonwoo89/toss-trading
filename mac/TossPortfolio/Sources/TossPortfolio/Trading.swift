import Foundation

// MARK: - 호가단위 (client/shared/lib/usTick.ts)

enum Tick {
    /// US 주식 최소 호가단위: $1 이상 $0.01, $1 미만 $0.0001.
    static func size(_ price: Double) -> Double { price < 1 ? 0.0001 : 0.01 }

    /// 해당 가격대의 호가단위로 내림. 부동소수 오차(1.15*100=114.999…)로 한 틱 덜 내려가지 않게 미세 보정.
    static func floor(_ v: Double) -> Double {
        let inv = (1 / size(v)).rounded()
        return (v * inv + 1e-6).rounded(.down) / inv
    }

    /// 가격 입력칸용 문자열 — 콤마 없이 $1 미만 4자리·그 외 2자리, 불필요한 0 제거.
    static func inputString(_ v: Double) -> String {
        var s = String(format: "%.\(abs(v) < 1 ? 4 : 2)f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s
    }
}

// MARK: - 수익률 매도 목표가 / 예상 실수익 (client/shared/lib/takeProfitSell.ts)

struct CostContext {
    var holdingQuantity: Double?
    var grossProfitLoss: Double?
    var profitLossCostDrag: Double?
    var costCommission: Double?
    var costTax: Double?
    /// 비용 스냅샷의 기준가(보유 lastPrice) — costDrag 를 매도가 비율로 보정할 때 사용.
    var referencePrice: Double?

    init(_ h: Holding?) {
        holdingQuantity = h?.quantity
        grossProfitLoss = h?.grossProfitLoss
        profitLossCostDrag = h?.profitLossCostDrag
        costCommission = h?.costCommission
        costTax = h?.costTax
        referencePrice = h?.currentPrice
    }
}

enum TakeProfit {
    private static let defaultCommission = 0.001
    private static let minGrossProfit = 0.01
    private static let maxCostRatio = 0.99

    private static func commissionRate(_ pct: Double?) -> Double {
        guard let pct, pct.isFinite else { return defaultCommission }
        return min(max(pct, 0), 5) / 100
    }
    /// 호가단위 내림 — $1 미만은 $0.0001 단위(센트로 자르면 $0.19대 종목에서 목표가가 최대 5%까지 부풀려진다).
    private static func roundUsd(_ p: Double) -> Double { Tick.floor(p) }
    /// 하한가는 올림 — 내림하면 목표 실수익에서 1센트 미달할 수 있다.
    private static func ceilUsd(_ p: Double) -> Double {
        let inv = (1 / Tick.size(p)).rounded()
        return (p * inv - 1e-6).rounded(.up) / inv
    }

    private static func scale(_ c: CostContext?, qty: Double) -> CostContext? {
        guard var c else { return nil }
        let ref = c.holdingQuantity ?? qty
        guard ref > 0 else { return c }
        let k = qty / ref
        if k == 1 { return c }
        c.grossProfitLoss = c.grossProfitLoss.map { $0 * k }
        c.profitLossCostDrag = c.profitLossCostDrag.map { $0 * k }
        c.costCommission = c.costCommission.map { $0 * k }
        c.costTax = c.costTax.map { $0 * k }
        return c
    }

    private static func inferTaxRate(gross: Double, costDrag: Double, commission: Double, tax: Double?) -> Double? {
        if let tax, tax > 0 {
            let taxable = gross - commission
            if taxable > minGrossProfit { return min(tax / taxable, 0.99) }
        }
        let implied = costDrag - commission
        if implied > 0 {
            let taxable = gross - commission
            if taxable > minGrossProfit { return min(implied / taxable, 0.99) }
        }
        return nil
    }

    private static func costDrag(_ c: CostContext?) -> Double? {
        c?.profitLossCostDrag ?? c?.costCommission.map { $0 + (c?.costTax ?? 0) }
    }

    /// 평단·목표 실수익률(비용 반영)로 지정가 역산 — 체결 시 실수익이 목표 % 이상이 되는 최소가.
    static func sellPrice(avg: Double, qty: Double, targetPct: Double, cost: CostContext?, commissionPct: Double?) -> Double {
        let target = targetPct / 100
        let comm = commissionRate(commissionPct)
        let purchase = qty * avg
        let targetProfit = purchase * target
        let scaled = scale(cost, qty: qty)

        // 왕복 수수료를 내고도 목표 실수익이 남는 최소 매도가 — 모든 경로의 하한.
        let floorPrice = ceilUsd(avg * (1 + target + comm) / (1 - comm))

        let grossRef = scaled?.grossProfitLoss
        let dragRef = costDrag(scaled)

        if let drag = dragRef, drag >= 0, let ref = scaled?.referencePrice, ref > 0 {
            let denom = qty - drag / ref
            if denom > qty * 0.5 {
                return max(ceilUsd(purchase * (1 + target) / denom), floorPrice)
            }
        }
        if let g = grossRef, g > minGrossProfit, let drag = dragRef, drag >= 0 {
            let ratio = min(drag / g, maxCostRatio)
            let needed = targetProfit / (1 - ratio)
            return max(roundUsd(avg + needed / qty), floorPrice)
        }
        let commission = scaled?.costCommission ?? 0
        if let g = grossRef, let drag = dragRef,
           let tax = inferTaxRate(gross: g, costDrag: drag, commission: commission, tax: scaled?.costTax) {
            let denomRaw = 1 - comm - tax
            let denom = denomRaw > 0.01 ? denomRaw : 0.01
            return max(roundUsd(avg * (target + 1 - tax) / denom), floorPrice)
        }
        return floorPrice
    }

    struct Estimate { let profit: Double; let ratePercent: Double }

    /// 주어진 매도가로 매도했을 때의 비용 반영 예상 실수익.
    static func estimate(avg: Double, qty: Double, sellPrice: Double, cost: CostContext?, reference: Double?, commissionPct: Double?) -> Estimate? {
        guard avg > 0, qty > 0, sellPrice > 0 else { return nil }
        let comm = commissionRate(commissionPct)
        let purchase = qty * avg
        let gross = (sellPrice - avg) * qty
        let scaled = scale(cost, qty: qty)
        let refPrice = reference ?? scaled?.referencePrice
        let grossRef = scaled?.grossProfitLoss
        let dragRef = costDrag(scaled)

        let net: Double
        if let drag = dragRef, drag >= 0, let r = refPrice, r > 0 {
            net = gross - drag * (sellPrice / r)
        } else if let g = grossRef, g > minGrossProfit, let drag = dragRef, drag >= 0 {
            net = gross * (1 - min(drag / g, maxCostRatio))
        } else {
            let commission = scaled?.costCommission ?? 0
            if let g = grossRef, let drag = dragRef,
               let tax = inferTaxRate(gross: g, costDrag: drag, commission: commission, tax: scaled?.costTax) {
                let rate = sellPrice * (1 - comm - tax) / avg - 1 + tax
                net = purchase * rate
            } else {
                let rate = sellPrice * (1 - comm) / avg - 1 - comm
                net = purchase * rate
            }
        }
        return Estimate(profit: net, ratePercent: net / purchase * 100)
    }

    // 손익분기 (client/shared/lib/commissionBreakEven.ts)
    static func roundTripBreakEven(_ price: Double, commissionPct: Double) -> Double {
        ((price * (1 + commissionPct / 100 * 2)) * 100).rounded() / 100
    }
    static func buyBreakEvenHint(buyPrice: Double, commissionPct: Double) -> String {
        let be = roundTripBreakEven(buyPrice, commissionPct: commissionPct)
        let markup = buyPrice > 0 ? (be - buyPrice) / buyPrice * 100 : nil
        if let m = markup, let t = Fmt.signedPercent(rate: m / 100, amount: m) { return "매수 후 손익분기 \(Fmt.usd(be)) (\(t))" }
        return "매수 후 손익분기 \(Fmt.usd(be))"
    }
}

// MARK: - 전일 종가 (marketAnalytics.ts resolvePreviousClose)

enum PreviousClose {
    /// 해당 일봉 세션(ET 날짜)의 애프터마켓 종료(20:00 ET) 시각.
    private static func cutoff(_ epoch: Double) -> Double {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        var c = cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: epoch))
        c.hour = 20; c.minute = 0; c.second = 0
        return (cal.date(from: c) ?? Date(timeIntervalSince1970: epoch + 86_400)).timeIntervalSince1970
    }

    /// 토스와 동일하게 '애프터마켓 종료' 시점에 방금 끝난 세션의 종가로 롤오버.
    static func resolve(_ daily: [Candle], now: Date = Date()) -> Double? {
        for c in daily.sorted(by: { $0.t < $1.t }).reversed() where cutoff(c.t) <= now.timeIntervalSince1970 {
            return c.c
        }
        return nil
    }
}

// MARK: - 주문 페이로드

enum OrderSide: String, Encodable { case buy = "BUY", sell = "SELL"
    var label: String { self == .buy ? "매수" : "매도" } }
enum OrderKind: String, Encodable { case limit = "LIMIT", market = "MARKET"
    var label: String { self == .limit ? "지정가" : "시장가" } }

struct OrderPayload: Encodable {
    var clientOrderId: String
    var symbol: String
    var side: OrderSide
    var orderType: OrderKind
    var quantity: Double?
    var orderAmount: Double?
    var price: Double?

    /// 접수 성공 메시지 / 확인창 요약 (formatOrderToast.ts)
    var summary: String {
        if let a = orderAmount { return "\(symbol) \(Fmt.usd(a)) \(orderType.label) \(side.label)" }
        let q = "\(Fmt.quantity(((quantity ?? 0) * 10000).rounded() / 10000))주"
        if orderType == .market { return "\(symbol) \(q) \(orderType.label) \(side.label)" }
        let p = price.map { "$" + Fmt.priceDigits($0) } ?? "—"
        return "\(symbol) \(q) \(p) \(orderType.label) \(side.label)"
    }
}

extension Fmt {
    /// 접수 메시지용 단가 — 최소 2자리, 최대 4자리.
    static func priceDigits(_ v: Double) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US"); f.numberStyle = .decimal
        f.minimumFractionDigits = 2; f.maximumFractionDigits = 4
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }
}
