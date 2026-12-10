import Foundation

// MARK: - Interval

/// server/lib/candle-aggregate.ts + client/shared/lib/candles.ts 포팅.
enum CandleInterval: String, CaseIterable, Identifiable {
    case m1 = "1m", m5 = "5m", m10 = "10m", m15 = "15m", m30 = "30m", d1 = "1d", w1 = "1w", mo1 = "1M"
    var id: String { rawValue }

    var label: String {
        switch self {
        case .m1: return "1분"
        case .m5: return "5분"
        case .m10: return "10분"
        case .m15: return "15분"
        case .m30: return "30분"
        case .d1: return "일"
        case .w1: return "주"
        case .mo1: return "월"
        }
    }

    /// 토스가 직접 주는 건 1분/일봉뿐 — 나머지는 소스 봉을 모아 만든다.
    var isNative: Bool { self == .m1 || self == .d1 }
    var sourceInterval: String { (self == .d1 || self == .w1 || self == .mo1) ? "1d" : "1m" }
    var isIntraday: Bool { sourceInterval == "1m" }
    var minuteFactor: Int? {
        switch self {
        case .m5: return 5
        case .m10: return 10
        case .m15: return 15
        case .m30: return 30
        default: return nil
        }
    }

    var defaultCount: Int {
        switch self {
        case .mo1: return 24
        case .w1: return 52
        case .m30: return 60
        case .m15: return 90
        default: return 120
        }
    }
    var historyCount: Int {
        switch self {
        case .m30: return 60
        case .m15: return 90
        default: return 200
        }
    }
    /// 웹 CANDLE_POLL_MS(500ms) — 봉 단위와 무관하게 동일. 응답이 끝난 뒤 다음 요청을 예약하는 체인이라 실제 간격은 이보다 길 수 있다.
    var pollSeconds: Double { 0.5 }

    /// 봉 하나의 대략적 길이(초) — 미래 영역 좌표↔시간 환산·분봉 공백 채우기에 사용.
    var seconds: Double {
        switch self {
        case .m1: return 60
        case .m5: return 300
        case .m10: return 600
        case .m15: return 900
        case .m30: return 1800
        case .d1: return 86_400
        case .w1: return 604_800
        case .mo1: return 2_592_000
        }
    }
    /// 분봉일 때만 공백 채우기 대상.
    var gapFillSeconds: Double? { isIntraday ? seconds : nil }

    func requiredSourceCount(_ target: Int) -> Int {
        if let f = minuteFactor { return target * f + f }
        if self == .w1 { return target * 7 + 7 }
        if self == .mo1 { return target * 31 + 31 }
        return min(target, 200)
    }
}

// MARK: - Models

struct Candle: Identifiable, Equatable {
    /// epoch seconds
    let t: Double
    /// 서버가 내려준(또는 집계로 만든) ISO 타임스탬프 — `before` 커서로 재사용.
    let label: String
    let o: Double, h: Double, l: Double, c: Double, v: Double
    var id: Double { t }
    var isUp: Bool { c >= o }
}

struct RawCandle: Decodable {
    let timestamp: String
    let openPrice: FlexNumber?
    let highPrice: FlexNumber?
    let lowPrice: FlexNumber?
    let closePrice: FlexNumber?
    let volume: FlexNumber?
}

struct CandlePageRaw: Decodable {
    let candles: [RawCandle]
    let nextBefore: String?
}

// MARK: - Aggregation

private struct Src {
    let ts: String
    let t: Double
    let o: Double, h: Double, l: Double, c: Double, v: Double
}

enum CandleTime {
    nonisolated(unsafe) private static let frac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    nonisolated(unsafe) private static let plain = ISO8601DateFormatter()

    static func parse(_ s: String) -> Double? {
        (frac.date(from: s) ?? plain.date(from: s))?.timeIntervalSince1970
    }

    static func offsetMinutes(_ ts: String) -> Int {
        guard ts.count >= 6 else { return 0 }
        let tail = ts.suffix(6)
        guard let sign = tail.first, sign == "+" || sign == "-", tail[tail.index(tail.startIndex, offsetBy: 3)] == ":",
              let h = Int(tail.dropFirst().prefix(2)), let m = Int(tail.suffix(2)) else { return 0 }
        return (sign == "+" ? 1 : -1) * (h * 60 + m)
    }

    /// 버킷 시작 시각을 참조 타임스탬프와 같은 오프셋 표기로 만든다(서버 formatBucketTimestamp).
    static func formatBucket(_ start: Double, reference: String) -> String {
        let off = offsetMinutes(reference)
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: off * 60)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.000"
        let base = f.string(from: Date(timeIntervalSince1970: start))
        if off == 0 { return base + "Z" }
        let a = abs(off)
        return String(format: "%@%@%02d:%02d", base, off >= 0 ? "+" : "-", a / 60, a % 60)
    }
}

enum CandleAggregator {
    fileprivate static func toSrc(_ raws: [RawCandle]) -> [Src] {
        raws.compactMap { r in
            guard let t = CandleTime.parse(r.timestamp) else { return nil }
            return Src(ts: r.timestamp, t: t,
                       o: r.openPrice?.value ?? 0, h: r.highPrice?.value ?? 0,
                       l: r.lowPrice?.value ?? 0, c: r.closePrice?.value ?? 0, v: r.volume?.value ?? 0)
        }.sorted { $0.t < $1.t }
    }

    private static func group(_ src: [Src], key: (Src) -> Double) -> [(Double, [Src])] {
        var order: [Double] = []
        var buckets: [Double: [Src]] = [:]
        for s in src {
            let k = key(s)
            if buckets[k] == nil { order.append(k) }
            buckets[k, default: []].append(s)
        }
        return order.map { ($0, buckets[$0]!) }
    }

    private static func make(_ g: [Src], t: Double, label: String) -> Candle {
        Candle(t: t, label: label, o: g.first!.o, h: g.map(\.h).max()!, l: g.map(\.l).min()!,
               c: g.last!.c, v: g.reduce(0) { $0 + $1.v })
    }

    fileprivate static func aggregate(_ src: [Src], interval: CandleInterval) -> [Candle] {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!

        if let f = interval.minuteFactor {
            let bucket = Double(f * 60)
            // 토스 1분봉 timestamp 는 분의 "끝" 기준 — 1분을 빼고 버킷팅해야 마지막 봉이 분리되지 않는다.
            return group(src) { (($0.t - 60) / bucket).rounded(.down) * bucket }.map { key, g in
                make(g, t: key, label: CandleTime.formatBucket(key, reference: g[0].ts))
            }
        }
        switch interval {
        case .w1:
            return group(src) { s in
                let d = Date(timeIntervalSince1970: s.t)
                let day = utc.component(.weekday, from: d) - 1 // 일=0
                let monday = utc.date(byAdding: .day, value: day == 0 ? -6 : 1 - day, to: d)!
                return utc.startOfDay(for: monday).timeIntervalSince1970
            }.map { _, g in make(g, t: g[0].t, label: g[0].ts) }
        case .mo1:
            return group(src) { s in
                let c = utc.dateComponents([.year, .month], from: Date(timeIntervalSince1970: s.t))
                return Double(c.year! * 100 + c.month!)
            }.map { _, g in make(g, t: g[0].t, label: g[0].ts) }
        default:
            return src.map { Candle(t: $0.t, label: $0.ts, o: $0.o, h: $0.h, l: $0.l, c: $0.c, v: $0.v) }
        }
    }
}

// MARK: - Fetch (server/routes/market.ts + fetch-source-candles.ts 포팅)

extension TossClient {
    private func fetchSource(symbol: String, interval: String, count: Int, before: String?, timeout: TimeInterval) async throws
        -> (candles: [RawCandle], nextBefore: String?)
    {
        var collected: [RawCandle] = []
        var cursor = before
        var nextBefore: String?
        let maxPer = 200
        let maxPages = Int((Double(count) / Double(maxPer)).rounded(.up)) + 1

        var page = 0
        while page < maxPages && collected.count < count {
            let pageCount = min(maxPer, count - collected.count)
            var q = ["symbol": symbol, "interval": interval, "count": String(pageCount), "adjusted": "true"]
            if let cursor { q["before"] = cursor }
            let data = try await request(path: "api/v1/candles", query: q, account: false, timeout: timeout)
            let res = try JSONDecoder().decode(Envelope<CandlePageRaw>.self, from: data).result
            nextBefore = res.nextBefore
            if res.candles.isEmpty { break }
            collected += res.candles
            if res.nextBefore == nil || res.candles.count < pageCount { break }
            cursor = res.nextBefore
            page += 1
        }
        return (collected, nextBefore)
    }

    func fetchCandles(symbol: String, interval: CandleInterval, count: Int, before: String? = nil, timeout: TimeInterval = 30) async throws
        -> (candles: [Candle], nextBefore: String?)
    {
        let sym = symbol.uppercased()
        let src = try await fetchSource(symbol: sym, interval: interval.sourceInterval,
                                        count: interval.requiredSourceCount(count), before: before, timeout: timeout)
        var candles = CandleAggregator.aggregate(CandleAggregator.toSrc(src.candles), interval: interval)
        candles = Array(candles.suffix(count)).filter { $0.o > 0 && $0.c > 0 }
        var next = src.nextBefore
        if !interval.isNative { next = (candles.first != nil && src.nextBefore != nil) ? candles.first!.label : nil }
        return (candles, next)
    }
}
