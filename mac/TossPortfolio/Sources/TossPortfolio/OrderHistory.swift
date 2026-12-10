import SwiftUI

// MARK: - 계산 (OrderHistoryModal.tsx 포팅)

enum OrderStats {
    static let statusLabels: [String: String] = [
        "FILLED": "체결", "PARTIALLY_FILLED": "부분 체결", "CANCELLED": "취소", "CANCELED": "취소",
        "EXPIRED": "만료", "REJECTED": "거부", "OPEN": "대기",
    ]
    static func statusLabel(_ o: OpenOrder) -> String { statusLabels[o.status] ?? o.status }

    static func quantityLabel(_ o: OpenOrder) -> String {
        if let f = o.filledQuantity, let q = o.quantity, f != q { return "\(Fmt.quantity(f))/\(Fmt.quantity(q))주" }
        guard let n = o.quantity ?? o.filledQuantity else { return "—" }
        return "\(Fmt.quantity(n))주"
    }

    static func priceLabel(_ o: OpenOrder) -> String {
        if o.orderType == "MARKET" { return "시장가" }
        guard let p = o.price else { return "—" }
        return "주당 $" + Fmt.priceDigits(p)
    }

    static func dateLabel(_ d: Date?) -> String {
        guard let d else { return "—" }
        let c = Calendar.current.dateComponents([.month, .day], from: d)
        return "\(c.month ?? 0).\(c.day ?? 0)"
    }

    /// KST 기준 YYYY-MM-DD (offsetDays 일 전).
    static func kstDate(daysAgo: Int) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
        let d = cal.date(byAdding: .day, value: -daysAgo, to: Date())!
        let c = cal.dateComponents([.year, .month, .day], from: d)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    // 종목별 집계 — 체결 수량 기준(취소·미체결분 제외)
    struct SymbolSummary: Identifiable {
        let symbol: String
        var buyCount = 0, sellCount = 0
        var buyQty = 0.0, buyAmount = 0.0, sellQty = 0.0, sellAmount = 0.0
        var id: String { symbol }
    }

    static func summarize(_ orders: [OpenOrder]) -> [SymbolSummary] {
        func execPrice(_ o: OpenOrder) -> Double? {
            if let p = o.executedPrice, p > 0 { return p }
            let qty = o.filledQuantity ?? o.quantity
            if let a = o.executedAmount, a > 0, let q = qty, q > 0 { return a / q }
            if let p = o.price, p > 0 { return p }
            return nil
        }
        var map: [String: SymbolSummary] = [:]
        for o in orders {
            let qty = (o.filledQuantity ?? 0) > 0 ? o.filledQuantity! : (o.status == "FILLED" ? (o.quantity ?? 0) : 0)
            guard qty > 0, let px = execPrice(o) else { continue }
            let sym = o.symbol.uppercased()
            var row = map[sym] ?? SymbolSummary(symbol: sym)
            if o.isBuy { row.buyCount += 1; row.buyQty += qty; row.buyAmount += qty * px }
            else { row.sellCount += 1; row.sellQty += qty; row.sellAmount += qty * px }
            map[sym] = row
        }
        return map.values.sorted { ($0.buyAmount + $0.sellAmount) > ($1.buyAmount + $1.sellAmount) }
    }

    // 오늘 실현 손익 — 평균단가법 재구성(토스와 동일 방식)
    struct DailyRow: Identifiable { let symbol: String; let realized: Double; let soldQty: Double; var id: String { symbol } }
    struct DailyPnl { let rows: [DailyRow]; let total: Double; let excluded: [String] }
    struct HoldingSnap { let quantity: Double; let averagePrice: Double }

    /// 1) 현재 보유에서 오늘 체결을 역순으로 되감아 장 시작 시점 평단 복원
    /// 2) 시간순 재생하며 각 매도 시점의 평단으로 (체결가 − 평단) × 수량 − 왕복 수수료 누적
    static func dailyPnl(_ orders: [OpenOrder], holdings: [String: HoldingSnap], commissionPct: Double) -> DailyPnl {
        let eps = 1e-6
        let rate = commissionPct / 100
        struct Ev { let isBuy: Bool; let price: Double; let qty: Double; let t: Double }
        var events: [String: [Ev]] = [:]
        var excluded = Set<String>()

        for o in orders {
            let filled = o.status == "FILLED" || (o.filledQuantity ?? 0) > 0
            guard filled else { continue }
            var price: Double?
            if let p = o.executedPrice, p > 0 { price = p }
            else if let a = o.executedAmount, a > 0, let q = o.filledQuantity ?? o.quantity, q > 0 { price = a / q }
            else if o.orderType == "LIMIT", let p = o.price, p > 0 { price = p }
            let q = (o.filledQuantity ?? 0) > 0 ? o.filledQuantity! : (o.quantity ?? 0)
            guard let price, q > 0 else { excluded.insert(o.symbol); continue }
            events[o.symbol, default: []].append(Ev(isBuy: o.isBuy, price: price, qty: q, t: o.orderedAt?.timeIntervalSince1970 ?? 0))
        }

        var rows: [DailyRow] = []
        for (symbol, var list) in events {
            if excluded.contains(symbol) { continue }   // 체결가 미상 주문이 섞이면 재구성이 어긋남
            list.sort { $0.t < $1.t }
            guard list.contains(where: { !$0.isBuy }) else { continue }

            // 1) 역순 되감기
            let snap = holdings[symbol.uppercased()]
            var qty = snap?.quantity ?? 0
            var avg: Double? = (snap?.averagePrice ?? 0) > 0 ? snap?.averagePrice : nil
            for e in list.reversed() {
                if e.isBuy {
                    let prevQty = qty - e.qty
                    if prevQty > eps, let a = avg { avg = (a * qty - e.price * e.qty) / prevQty; qty = prevQty }
                    else { qty = 0; avg = nil }   // 이 매수로 포지션이 시작됨
                } else { qty += e.qty }            // 매도 되감기 — 평단 불변
            }
            if qty > eps, avg == nil { excluded.insert(symbol); continue }   // 이월 평단 복원 불가

            // 2) 시간순 재생
            var runQty = qty, runAvg = avg, realized = 0.0, sold = 0.0, broken = false
            for e in list {
                if e.isBuy {
                    runAvg = (runQty > eps && runAvg != nil) ? (runAvg! * runQty + e.price * e.qty) / (runQty + e.qty) : e.price
                    runQty += e.qty
                } else {
                    guard let a = runAvg, runQty > eps else { broken = true; break }
                    let sq = min(e.qty, runQty)
                    realized += (e.price - a) * sq - (e.price + a) * sq * rate
                    sold += sq; runQty -= sq
                }
            }
            if broken { excluded.insert(symbol); continue }
            rows.append(DailyRow(symbol: symbol, realized: realized, soldQty: sold))
        }
        rows.sort { abs($0.realized) > abs($1.realized) }
        return DailyPnl(rows: rows, total: rows.reduce(0) { $0 + $1.realized },
                        excluded: excluded.filter { s in !rows.contains { $0.symbol == s } }.sorted())
    }
}

// MARK: - 모델

@MainActor
final class OrderHistoryModel: ObservableObject {
    static let ranges: [(label: String, days: Int)] = [("오늘", 0), ("1주", 7), ("1개월", 30), ("3개월", 90)]

    @Published var rangeDays = 7 { didSet { if oldValue != rangeDays { Task { await load(reset: true) } } } }
    @Published var bySymbol = false
    @Published var orders: [OpenOrder] = []
    @Published var hasNext = false
    @Published var loading = false
    @Published var error: String?
    @Published var today: OrderStats.DailyPnl?
    @Published var commissionPct: Double = 0.015

    private var client: TossClient?
    private var cursor: String?

    init() { if case .success(let c) = TossClient.shared { client = c } }

    func start(holdings: [Holding]) async {
        await load(reset: true)
        await loadToday(holdings: holdings)
    }

    func load(reset: Bool) async {
        guard let client, !loading else { return }
        loading = true; error = nil
        defer { loading = false }
        do {
            let r = try await client.orders(status: "CLOSED", from: OrderStats.kstDate(daysAgo: rangeDays), to: OrderStats.kstDate(daysAgo: 0),
                                            limit: 50, cursor: reset ? nil : cursor)
            orders = reset ? r.orders : orders + r.orders
            cursor = r.nextCursor; hasNext = r.hasNext
        } catch { self.error = error.localizedDescription }
    }

    /// 당일 실현 손익(추정) — 선택한 기간과 무관하게 항상 '오늘' 체결 기준으로 별도 조회.
    private func loadToday(holdings: [Holding]) async {
        guard let client else { return }
        if let c = try? await client.usCommissionRatePercent() { commissionPct = c }
        let todayOrders = (try? await client.orders(status: "CLOSED", from: OrderStats.kstDate(daysAgo: 0),
                                                    to: OrderStats.kstDate(daysAgo: 0), limit: 100))?.orders ?? []
        let snap = Dictionary(holdings.filter { ($0.averagePrice ?? 0) > 0 }.map {
            ($0.symbol.uppercased(), OrderStats.HoldingSnap(quantity: $0.quantity, averagePrice: $0.averagePrice!))
        }, uniquingKeysWith: { a, _ in a })
        today = OrderStats.dailyPnl(todayOrders, holdings: snap, commissionPct: commissionPct)
    }
}

// MARK: - 화면 (시트)

struct OrderHistoryView: View {
    @EnvironmentObject var portfolio: PortfolioStore
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m = OrderHistoryModel()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("주문 내역").font(.system(size: 17).weight(.semibold))
                Spacer()
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(.secondary) }
                    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
            }
            .padding(16)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    filters
                    pnlBox
                    if let e = m.error { Label(e, systemImage: "exclamationmark.triangle.fill").font(.system(size: 14)).foregroundStyle(Palette.up).textSelection(.enabled) }
                    list
                    foot
                }
                .padding(16)
            }
        }
        .frame(width: 540, height: 660)
        .task { await m.start(holdings: portfolio.holdings) }
    }

    private var filters: some View {
        HStack {
            chips(OrderHistoryModel.ranges.map { ($0.label, m.rangeDays == $0.days) }) { i in m.rangeDays = OrderHistoryModel.ranges[i].days }
            Spacer()
            chips([("건별", !m.bySymbol), ("종목별", m.bySymbol)]) { i in m.bySymbol = (i == 1) }
        }
    }

    private func chips(_ items: [(String, Bool)], _ onTap: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 6) {
            ForEach(items.indices, id: \.self) { i in
                Button { onTap(i) } label: {
                    Text(items[i].0).font(.system(size: 12).weight(.medium))
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(Capsule().fill(items[i].1 ? Color.accentColor.opacity(0.25) : Color.primary.opacity(0.08)))
                        .foregroundStyle(items[i].1 ? Color.primary : Color.secondary)
                }.buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder private var pnlBox: some View {
        if let d = m.today, !(d.rows.isEmpty && d.excluded.isEmpty) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("오늘 실현 손익 (추정)").font(.system(size: 14))
                    Spacer()
                    Text("\(d.total >= 0 ? "+" : "-")$\(String(format: "%.2f", abs(d.total)))")
                        .font(.system(size: 15, weight: .bold).monospacedDigit()).foregroundStyle(Palette.pl(d.total))
                }
                if !d.rows.isEmpty {
                    HStack(spacing: 12) {
                        ForEach(d.rows) { r in
                            Text("\(r.symbol) \(r.realized >= 0 ? "+" : "-")$\(String(format: "%.2f", abs(r.realized)))")
                                .font(.system(size: 12).monospacedDigit()).foregroundStyle(Palette.pl(r.realized))
                        }
                    }
                }
                Text("매도 시점 평단 기준(평균단가법 재구성) − 왕복 수수료(\(String(format: "%.2f", m.commissionPct * 2))%)"
                     + (d.excluded.isEmpty ? "" : " · 계산 불가 제외: \(d.excluded.joined(separator: ", "))"))
                    .font(.system(size: 12)).foregroundStyle(.secondary)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.06)))
        }
    }

    @ViewBuilder private var list: some View {
        if m.orders.isEmpty && !m.loading && m.error == nil {
            Text("해당 기간에 종료된 주문이 없습니다.").font(.system(size: 14)).foregroundStyle(.secondary)
        } else if m.bySymbol {
            VStack(spacing: 0) {
                ForEach(OrderStats.summarize(m.orders)) { r in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(r.symbol).font(.system(size: 15).weight(.semibold))
                        if r.buyQty > 0 {
                            Text("매수 \(r.buyCount)건 · \(Fmt.quantity(r.buyQty))주 · \(Fmt.usd(r.buyAmount)) (평균 \(Fmt.usd(r.buyAmount / r.buyQty)))")
                                .font(.system(size: 14).monospacedDigit()).foregroundStyle(Palette.up)
                        }
                        if r.sellQty > 0 {
                            Text("매도 \(r.sellCount)건 · \(Fmt.quantity(r.sellQty))주 · \(Fmt.usd(r.sellAmount)) (평균 \(Fmt.usd(r.sellAmount / r.sellQty)))")
                                .font(.system(size: 14).monospacedDigit()).foregroundStyle(Palette.down)
                        }
                    }
                    .padding(.vertical, 8).frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                }
            }
            Text("체결 수량 기준(취소 제외) · 현재 불러온 내역 집계\(m.hasNext ? " — '더 보기'로 범위를 넓힐 수 있어요" : "")")
                .font(.system(size: 12)).foregroundStyle(.secondary)
        } else {
            VStack(spacing: 0) {
                ForEach(m.orders) { o in
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("\(OrderStats.dateLabel(o.orderedAt)) \(o.symbol)").font(.system(size: 15).weight(.semibold))
                            Text("\(o.isBuy ? "매수" : "매도") · \(OrderStats.statusLabel(o))")
                                .font(.system(size: 12)).foregroundStyle(o.isBuy ? Palette.up : Palette.down)
                        }
                        Spacer()
                        Text("\(OrderStats.priceLabel(o)) · \(OrderStats.quantityLabel(o))").font(.system(size: 14).monospacedDigit())
                    }
                    .padding(.vertical, 8)
                    Divider()
                }
            }
        }
    }

    private var foot: some View {
        HStack {
            if m.loading { ProgressView().controlSize(.small); Text("불러오는 중…").font(.system(size: 12)).foregroundStyle(.secondary) }
            else if m.hasNext { Button("더 보기") { Task { await m.load(reset: false) } }.controlSize(.small) }
        }
        .frame(maxWidth: .infinity, alignment: .center)
    }
}
