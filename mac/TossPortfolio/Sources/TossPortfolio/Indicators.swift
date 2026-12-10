import Foundation

// MARK: - 볼린저밴드 (bollingerBands.ts) — 기간 20, 표준편차 2(모집단)

struct BBPoint { let t: Double; let upper: Double; let middle: Double; let lower: Double }

// MARK: - 슈퍼트렌드 (supertrend.ts) — ATR(10) × 3

struct STPoint { let t: Double; let value: Double; let isUp: Bool }

// MARK: - 매물대 (volumeProfile.ts)

struct VPBin { let low: Double; let high: Double; var up: Double; var down: Double }
struct VolumeProfile { let bins: [VPBin]; let maxTotal: Double }

enum VolumeProfileMode: String { case total, updown }

enum Indicators {
    static func bollinger(_ candles: [Candle], period: Int = 20, k: Double = 2) -> [BBPoint] {
        let c = candles.sorted { $0.t < $1.t }
        guard c.count >= period else { return [] }
        var out: [BBPoint] = []
        for i in (period - 1)..<c.count {
            let closes = c[(i - period + 1)...i].map(\.c)
            let mean = closes.reduce(0, +) / Double(period)
            let variance = closes.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / Double(period)
            let sd = variance.squareRoot()
            out.append(BBPoint(t: c[i].t, upper: mean + k * sd, middle: mean, lower: mean - k * sd))
        }
        return out
    }

    /// ATR 기반 추세추종. 밴드는 추세 방향으로만 좁혀지게 락, 종가 돌파/이탈로 방향 전환.
    static func supertrend(_ c: [Candle], period: Int = 10, multiplier: Double = 3) -> [STPoint] {
        let n = c.count
        guard n >= period + 1 else { return [] }
        var tr = [Double](repeating: 0, count: n)
        tr[0] = c[0].h - c[0].l
        for i in 1..<n { tr[i] = max(c[i].h - c[i].l, abs(c[i].h - c[i - 1].c), abs(c[i].l - c[i - 1].c)) }

        // Wilder RMA — period 구간 평균으로 시드 후 점화식
        var atr = [Double](repeating: .nan, count: n)
        atr[period - 1] = tr[0..<period].reduce(0, +) / Double(period)
        if n > period { for i in period..<n { atr[i] = (atr[i - 1] * Double(period - 1) + tr[i]) / Double(period) } }

        var out: [STPoint] = []
        var prevUpper = 0.0, prevLower = 0.0, prevUp = true, started = false
        for i in (period - 1)..<n {
            let a = atr[i]
            guard a.isFinite else { continue }
            let hl2 = (c[i].h + c[i].l) / 2
            let upperBasic = hl2 + multiplier * a, lowerBasic = hl2 - multiplier * a
            let prevClose = i > 0 ? c[i - 1].c : c[i].c

            let finalUpper: Double, finalLower: Double
            if !started { finalUpper = upperBasic; finalLower = lowerBasic }
            else {
                finalUpper = (upperBasic < prevUpper || prevClose > prevUpper) ? upperBasic : prevUpper
                finalLower = (lowerBasic > prevLower || prevClose < prevLower) ? lowerBasic : prevLower
            }
            let isUp: Bool
            if !started { isUp = c[i].c >= hl2 }
            else if !prevUp { isUp = c[i].c > finalUpper }
            else { isUp = !(c[i].c < finalLower) }

            out.append(STPoint(t: c[i].t, value: isUp ? finalLower : finalUpper, isUp: isUp))
            prevUpper = finalUpper; prevLower = finalLower; prevUp = isUp; started = true
        }
        return out
    }

    /// 로드된 캔들 전체의 가격 범위를 binCount 구간으로 나누고, 거래량을 고~저 범위와 겹치는 구간에 비례 배분.
    static func volumeProfile(_ candles: [Candle], bins binCount: Int = 30) -> VolumeProfile? {
        guard candles.count >= 2, binCount >= 1 else { return nil }
        let lo = candles.map(\.l).min()!, hi = candles.map(\.h).max()!
        guard lo.isFinite, hi.isFinite, hi > lo else { return nil }
        let step = (hi - lo) / Double(binCount)
        var bins = (0..<binCount).map { VPBin(low: lo + Double($0) * step, high: lo + Double($0 + 1) * step, up: 0, down: 0) }

        for c in candles {
            let l = c.l, h = max(c.h, l + step * 1e-6)   // 고가=저가(도지) 방어
            let span = h - l
            let up = c.c >= c.o
            let s = max(0, min(binCount - 1, Int(((l - lo) / step).rounded(.down))))
            let e = max(0, min(binCount - 1, Int(((h - lo) / step).rounded(.up)) - 1))
            guard s <= e else { continue }
            for i in s...e {
                let overlap = min(h, bins[i].high) - max(l, bins[i].low)
                if overlap <= 0 { continue }
                let share = c.v * (overlap / span)
                if up { bins[i].up += share } else { bins[i].down += share }
            }
        }
        return VolumeProfile(bins: bins, maxTotal: max(1, bins.map { $0.up + $0.down }.max() ?? 1))
    }

    /// 거래가 없어 비는 분봉 구간을 직전 종가의 플랫 캔들(거래량 0)로 채운다 — 표시 전용(CandleChart.tsx fillCandleGaps).
    /// 큰 공백(밤사이/휴장, 24봉 초과)은 건드리지 않는다.
    static func fillGaps(_ candles: [Candle], intervalSec: Double?) -> [Candle] {
        guard let iv = intervalSec, candles.count >= 2 else { return candles }
        var out = [candles[0]]
        for cur in candles.dropFirst() {
            let prev = out[out.count - 1]
            let missing = Int(((cur.t - prev.t) / iv).rounded()) - 1
            if missing > 0 && missing <= 24 {
                for k in 1...missing {
                    out.append(Candle(t: prev.t + Double(k) * iv, label: prev.label, o: prev.c, h: prev.c, l: prev.c, c: prev.c, v: 0))
                }
            }
            out.append(cur)
        }
        return out
    }
}

// MARK: - 그림(드로잉)

struct DrawPoint: Codable, Equatable { let t: Double; let price: Double }

struct DrawStroke: Codable, Identifiable, Equatable {
    enum Kind: String, Codable { case free, hline }
    var id = UUID()
    let kind: Kind
    /// hline 기준가
    let price: Double
    var points: [DrawPoint]
}

enum DrawingStore {
    private static let maxStrokes = 60, maxPoints = 400
    private static func key(_ s: String) -> String { "drawings.\(s.uppercased())" }

    static func load(_ symbol: String) -> [DrawStroke] {
        guard let d = UserDefaults.standard.data(forKey: key(symbol)),
              let list = try? JSONDecoder().decode([DrawStroke].self, from: d) else { return [] }
        return Array(list.prefix(maxStrokes))
    }

    static func save(_ symbol: String, _ strokes: [DrawStroke]) {
        let compact = strokes.suffix(maxStrokes).map { DrawStroke(id: $0.id, kind: $0.kind, price: $0.price, points: Array($0.points.prefix(maxPoints))) }
        if let d = try? JSONEncoder().encode(compact) { UserDefaults.standard.set(d, forKey: key(symbol)) }
    }
}
