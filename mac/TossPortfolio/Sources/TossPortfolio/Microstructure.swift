import Foundation

// MARK: - 모델

struct BookLevel: Equatable { let price: Double; let quantity: Double }
struct TradeTick: Equatable { let price: Double; let quantity: Double; let t: Double }

struct ClassifiedTrade: Identifiable {
    enum Side { case buy, sell }
    let id: Int
    let price: Double
    let quantity: Double
    let side: Side?
}

struct DaySummary {
    let open: Double, high: Double, low: Double, volume: Double
    let vwap: Double?
}

// MARK: - 계산 (client/shared/lib/marketMicrostructure.ts, marketAnalytics.ts 포팅)

enum Micro {
    static func bestBid(_ bids: [BookLevel]) -> Double? { bids.map(\.price).max() }
    static func bestAsk(_ asks: [BookLevel]) -> Double? { asks.map(\.price).min() }

    private static func usd(_ v: Double) -> String { Fmt.priceDigits(v) }   // 최소 2·최대 4자리

    /// "$0.01 (0.602%)" — 호가가 비었거나 교차되면 "—".
    static func spreadText(bids: [BookLevel], asks: [BookLevel]) -> String {
        guard let bb = bestBid(bids), let ba = bestAsk(asks), ba > bb, bb > 0 else { return "—" }
        let spread = ba - bb
        let mid = (ba + bb) / 2
        let pct = mid > 0 ? " (" + String(format: "%.3f", spread / mid * 100) + "%)" : ""
        return "$" + usd(spread) + pct
    }

    /// 체결 방향 추정(업틱=매수, 다운틱=매도, 동가는 직전 방향 유지 — 첫 체결은 중간값 기준). 최신순 반환.
    static func classify(_ trades: [TradeTick], bids: [BookLevel], asks: [BookLevel]) -> [ClassifiedTrade] {
        guard !trades.isEmpty else { return [] }
        var mid: Double?
        if let bb = bestBid(bids), let ba = bestAsk(asks) { mid = (bb + ba) / 2 }

        var prevPrice: Double?
        var prevSide: ClassifiedTrade.Side?
        var out: [ClassifiedTrade] = []
        for (i, t) in trades.sorted(by: { $0.t < $1.t }).enumerated() {
            var side: ClassifiedTrade.Side?
            if let pp = prevPrice {
                side = t.price > pp ? .buy : t.price < pp ? .sell : prevSide
            } else if let mid {
                side = t.price >= mid ? .buy : .sell
            }
            if let side { prevSide = side }
            prevPrice = t.price
            out.append(ClassifiedTrade(id: i, price: t.price, quantity: t.quantity, side: side))
        }
        return out.reversed()
    }

    struct Flow { let buy: Double; let sell: Double; let text: String }

    static func tradeFlow(_ trades: [TradeTick], bids: [BookLevel], asks: [BookLevel]) -> Flow {
        guard !trades.isEmpty else { return Flow(buy: 0, sell: 0, text: "—") }
        var buy = 0.0, sell = 0.0
        for t in classify(trades, bids: bids, asks: asks) {
            if t.side == .buy { buy += t.quantity } else if t.side == .sell { sell += t.quantity }
        }
        let total = buy + sell
        let ratio = total > 0 ? buy / total : 0.5
        return Flow(buy: buy, sell: sell,
                    text: "매수 \(Int((ratio * 100).rounded()))% · \(Fmt.quantity(buy))/\(Fmt.quantity(sell))")
    }

    /// 219만 7,000 식의 만 단위 표기(토스풍).
    static func volumeKr(_ v: Double) -> String {
        guard v.isFinite, v > 0 else { return "—" }
        let r = Int(v.rounded())
        func grouped(_ n: Int) -> String { let f = NumberFormatter(); f.numberStyle = .decimal; f.locale = Locale(identifier: "ko_KR"); return f.string(from: NSNumber(value: n)) ?? "\(n)" }
        if r < 10_000 { return grouped(r) }
        let man = r / 10_000, rest = r % 10_000
        return rest > 0 ? "\(grouped(man))만 \(grouped(rest))" : "\(grouped(man))만"
    }

    /// 오늘 세션의 시가·고저·거래량·VWAP. 분봉은 KST 오늘 캔들, 일·주·월봉은 마지막 봉 기준(로드된 범위 내 근사치).
    static func daySummary(_ candles: [Candle], interval: CandleInterval, now: Date = Date()) -> DaySummary? {
        guard !candles.isEmpty else { return nil }
        let today: [Candle]
        if !interval.isIntraday {
            today = [candles[candles.count - 1]]
        } else {
            var cal = Calendar(identifier: .gregorian)
            cal.timeZone = TimeZone(identifier: "Asia/Seoul")!
            let key = cal.dateComponents([.year, .month, .day], from: now)
            today = candles.filter { cal.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: $0.t)) == key }
        }
        guard !today.isEmpty else { return nil }
        let sorted = today.sorted { $0.t < $1.t }
        var high = -Double.infinity, low = Double.infinity, volume = 0.0, num = 0.0
        for c in sorted {
            high = max(high, c.h); low = min(low, c.l); volume += c.v
            num += (c.h + c.l + c.c) / 3 * c.v
        }
        return DaySummary(open: sorted[0].o, high: high, low: low, volume: volume, vwap: volume > 0 ? num / volume : nil)
    }
}
