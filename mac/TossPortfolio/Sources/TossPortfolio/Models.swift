import Foundation

/// 토스 응답은 숫자를 문자열로 주기도 하고 숫자로 주기도 한다 — 둘 다 허용.
struct FlexNumber: Decodable {
    let value: Double?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self) { value = d }
        else if let s = try? c.decode(String.self) { value = Double(s) }
        else { value = nil }
    }
}

struct Envelope<T: Decodable>: Decodable { let result: T }

struct BuyingPowerRaw: Decodable { let cashBuyingPower: FlexNumber? }

struct HoldingsRaw: Decodable { let items: [HoldingRaw] }

struct HoldingRaw: Decodable {
    let symbol: String
    let name: String?
    let marketCountry: String?
    let currency: String?
    let quantity: FlexNumber?
    let lastPrice: FlexNumber?
    let averagePurchasePrice: FlexNumber?
    struct MarketValue: Decodable { let purchaseAmount: FlexNumber?; let amount: FlexNumber? }
    struct ProfitLoss: Decodable { let amount: FlexNumber?; let amountAfterCost: FlexNumber?; let rate: FlexNumber?; let rateAfterCost: FlexNumber? }
    struct Cost: Decodable { let commission: FlexNumber?; let tax: FlexNumber? }
    let marketValue: MarketValue?
    let profitLoss: ProfitLoss?
    let cost: Cost?
}

struct OrdersPageRaw: Decodable {
    let orders: [OrderRaw]
    let nextCursor: String?
    let hasNext: Bool?
}

struct OrderRaw: Decodable {
    let orderId: String
    let symbol: String
    let side: String
    let orderType: String?
    let status: String?
    let quantity: FlexNumber?
    let price: FlexNumber?
    let orderedAt: String?
    /// 체결 평균가/금액 필드명이 확정이 아니라 후보를 모두 받는다(웹 OrderRaw 와 동일).
    struct Execution: Decodable {
        let filledQuantity: FlexNumber?
        let averageFilledPrice: FlexNumber?
        let averagePrice: FlexNumber?
        let avgPrice: FlexNumber?
        let filledAmount: FlexNumber?
        let amount: FlexNumber?
    }
    let execution: Execution?
}

// MARK: - Domain (client/shared/lib/mapPortfolio.ts 포팅)

struct Holding: Identifiable, Equatable {
    var id: String { symbol }
    let symbol: String
    let name: String
    let quantity: Double
    let averagePrice: Double?
    let currentPrice: Double?
    let purchaseAmount: Double?
    let marketValue: Double?
    let profitLoss: Double?
    let profitLossRate: Double?
    // 수익률 매도·예상 실수익 계산용 비용 스냅샷(mapPortfolio.ts 의 gross/costDrag/commission/tax)
    let grossProfitLoss: Double?
    let profitLossCostDrag: Double?
    let costCommission: Double?
    let costTax: Double?

    init(_ raw: HoldingRaw) {
        let qty = raw.quantity?.value ?? 0
        let avg = raw.averagePurchasePrice?.value
        let cur = raw.lastPrice?.value
        symbol = raw.symbol
        name = raw.name ?? raw.symbol
        quantity = qty
        averagePrice = avg
        currentPrice = cur
        purchaseAmount = raw.marketValue?.purchaseAmount?.value ?? avg.map { qty * $0 }
        marketValue = raw.marketValue?.amount?.value ?? cur.map { qty * $0 }
        // 비용 반영 손익을 우선, 없으면 gross.
        profitLoss = raw.profitLoss?.amountAfterCost?.value ?? raw.profitLoss?.amount?.value
        profitLossRate = raw.profitLoss?.rateAfterCost?.value ?? raw.profitLoss?.rate?.value
        let gross = raw.profitLoss?.amount?.value
        let after = raw.profitLoss?.amountAfterCost?.value
        grossProfitLoss = gross
        // 비용 반영 손익이 응답에 실제 있을 때만 신뢰(없다고 gross 로 대체하면 비용=0 으로 오해석)
        profitLossCostDrag = (gross != nil && after != nil) ? gross! - after! : nil
        costCommission = raw.cost?.commission?.value
        costTax = raw.cost?.tax?.value
    }
}

struct OpenOrder: Identifiable, Equatable {
    var id: String { orderId }
    let orderId: String
    let symbol: String
    let isBuy: Bool
    let orderType: String
    let status: String
    let quantity: Double?
    let filledQuantity: Double?
    let price: Double?
    let orderedAt: Date?
    /// 체결 평균가 / 체결 금액(있으면) — 손익 추정·종목별 집계에 사용.
    let executedPrice: Double?
    let executedAmount: Double?

    init(orderId: String, symbol: String, isBuy: Bool, orderType: String, status: String, quantity: Double?,
         filledQuantity: Double?, price: Double?, orderedAt: Date?, executedPrice: Double?, executedAmount: Double?) {
        self.orderId = orderId; self.symbol = symbol; self.isBuy = isBuy; self.orderType = orderType; self.status = status
        self.quantity = quantity; self.filledQuantity = filledQuantity; self.price = price; self.orderedAt = orderedAt
        self.executedPrice = executedPrice; self.executedAmount = executedAmount
    }

    init(_ raw: OrderRaw) {
        orderId = raw.orderId
        symbol = raw.symbol
        isBuy = raw.side == "BUY"
        orderType = raw.orderType ?? ""
        status = raw.status ?? ""
        quantity = raw.quantity?.value
        filledQuantity = raw.execution?.filledQuantity?.value
        price = raw.price?.value
        let ex = raw.execution
        executedPrice = ex?.averageFilledPrice?.value ?? ex?.averagePrice?.value ?? ex?.avgPrice?.value
        executedAmount = ex?.filledAmount?.value ?? ex?.amount?.value
        orderedAt = raw.orderedAt.flatMap { s in
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
        }
    }
}

extension OpenOrder {
    /// 검증용 합성 주문(체결 완료).
    static func test(id: String, buy: Bool, qty: Double, price: Double, t: Double) -> OpenOrder {
        OpenOrder(orderId: id, symbol: "TEST", isBuy: buy, orderType: "LIMIT", status: "FILLED", quantity: qty,
                  filledQuantity: qty, price: price, orderedAt: Date(timeIntervalSince1970: t), executedPrice: price, executedAmount: nil)
    }
}
