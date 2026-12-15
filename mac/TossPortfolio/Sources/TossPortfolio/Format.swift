import SwiftUI

/// client/shared/lib/formatHoldings.ts 포팅.
enum Fmt {
    private static func number(_ v: Double, min: Int, max: Int) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US")
        f.numberStyle = .decimal
        f.minimumFractionDigits = min
        f.maximumFractionDigits = max
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }

    static func usd(_ v: Double?) -> String {
        guard let v else { return "—" }
        return "$" + number(v, min: 2, max: 2)
    }

    /// 단가: $1 미만은 소수 4자리까지.
    static func price(_ v: Double?) -> String {
        guard let v else { return "—" }
        return "$" + number(v, min: 2, max: abs(v) < 1 ? 4 : 2)
    }

    static func signedUsd(_ v: Double?) -> String {
        guard let v else { return "—" }
        let s = number(abs(v), min: 2, max: 2)
        return v < 0 ? "-$\(s)" : "+$\(s)"
    }

    static func signedPercent(rate: Double?, amount: Double?) -> String? {
        guard let rate else { return nil }
        let dir = amount ?? rate
        let sign = dir > 0 ? "+" : dir < 0 ? "-" : "+"
        let a = abs(rate)
        let pct = a <= 1 ? a * 100 : a
        return String(format: "%@%.2f%%", sign, pct)
    }

    /// 이미 % 단위인 값(예: 0.95 = 0.95%)용 — `signedPercent(rate:)` 의 '1 이하면 비율' 추정을 타지 않는다.
    static func signedPercent(percent: Double, amount: Double? = nil) -> String {
        let dir = amount ?? percent
        let sign = dir > 0 ? "+" : dir < 0 ? "-" : "+"
        return String(format: "%@%.2f%%", sign, abs(percent))
    }

    static func profitLoss(amount: Double?, rate: Double?) -> String {
        if amount == nil && rate == nil { return "—" }
        let a = signedUsd(amount)
        if let r = signedPercent(rate: rate, amount: amount) { return "\(a) (\(r))" }
        return a
    }

    static func quantity(_ v: Double) -> String { number(v, min: 0, max: 4) }

    /// 단가 차액(부호 포함): $1 미만 변동은 4자리까지.
    static func signedPrice(_ v: Double) -> String {
        let s = number(abs(v), min: 2, max: abs(v) < 1 ? 4 : 2)
        return v < 0 ? "-$\(s)" : "+$\(s)"
    }
}

enum Palette {
    /// 한국식: 상승=빨강, 하락=파랑 (theme.css 의 --color-up / --color-down).
    static let up = Color(red: 0xE7 / 255, green: 0x4C / 255, blue: 0x5E / 255)
    static let down = Color(red: 0x4A / 255, green: 0x8F / 255, blue: 0xE7 / 255)

    static func pl(_ v: Double?) -> Color {
        guard let v, v != 0 else { return .secondary }
        return v > 0 ? up : down
    }
}
