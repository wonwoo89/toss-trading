import Foundation

// MARK: - Nasdaq Trade Halts RSS (https://www.nasdaqtrader.com/rss.aspx?feed=tradehalts)
// 토스 API 와 무관한 외부 출처 — 거래정지/변동성 정지 종목을 알려준다. 시각은 미 동부시간(ET).

struct TradeHalt: Equatable {
    let symbol: String
    let name: String
    let market: String
    let reasonCode: String
    let haltedAt: Date?
    /// 시세 재개(quote) 시각. 없으면 아직 재개 일정 미정.
    let resumptionQuoteAt: Date?
    /// 거래 재개 시각 — 값이 있으면 이미 거래가 재개됐다는 뜻.
    let resumptionTradeAt: Date?

    var isActive: Bool { resumptionTradeAt == nil }
    var isLULD: Bool { reasonCode == "LUDP" || reasonCode == "LUDS" }

    var reasonLabel: String { Self.reasonLabels[reasonCode] ?? reasonCode }

    static let reasonLabels: [String: String] = [
        "T1": "뉴스 대기", "T2": "뉴스 공개", "T3": "뉴스·재개 시각 공지", "T5": "단일종목 거래정지", "T6": "비정상 시장활동",
        "T7": "단일종목 정지·추가정보", "T8": "ETF 거래정지", "T12": "추가정보 요청",
        "H4": "상장기준 미충족", "H9": "공시 미제출", "H10": "SEC 거래정지", "H11": "규제 사유",
        "O1": "운영상 정지", "IPO1": "IPO 미개시", "M1": "기업행위", "M2": "호가 불가",
        "LUDP": "변동성 정지(LULD)", "LUDS": "변동성 정지(스트래들)", "MWC1": "시장 서킷브레이커 1단계",
        "MWC2": "시장 서킷브레이커 2단계", "MWC3": "시장 서킷브레이커 3단계", "MWC0": "서킷브레이커 이월",
        "R4": "자격 충족(재개)", "R9": "필터 충족(재개)", "C3": "발행사 뉴스 종료", "C4": "발행사 뉴스 종료(재개 대기)",
        "C9": "필터 충족(재개 대기)", "C11": "거래 재개 예정",
    ]
}

enum TradeHalts {
    static let url = URL(string: "https://www.nasdaqtrader.com/rss.aspx?feed=tradehalts")!

    static func fetch(timeout: TimeInterval = 8) async throws -> [TradeHalt] {
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw NSError(domain: "TradeHalts", code: http.statusCode, userInfo: [NSLocalizedDescriptionKey: "Nasdaq 거래정지 피드 오류 (HTTP \(http.statusCode))"])
        }
        return parse(data)
    }

    /// 종목별 가장 최근 정지 1건만 남긴다(같은 날 정지→재개→재정지 반복 대응).
    static func latestBySymbol(_ halts: [TradeHalt]) -> [String: TradeHalt] {
        var out: [String: TradeHalt] = [:]
        for h in halts {
            if let cur = out[h.symbol], (cur.haltedAt ?? .distantPast) >= (h.haltedAt ?? .distantPast) { continue }
            out[h.symbol] = h
        }
        return out
    }

    static func parse(_ data: Data) -> [TradeHalt] {
        let p = Parser()
        let xml = XMLParser(data: data)
        xml.delegate = p
        xml.parse()
        return p.items
    }

    private static let et = TimeZone(identifier: "America/New_York")!

    /// "12/04/2026" + "09:45:43(.360)" → Date (ET). 시간이 비어 있으면 nil.
    static func date(_ d: String, _ t: String) -> Date? {
        let ds = d.trimmingCharacters(in: .whitespacesAndNewlines), ts = t.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !ds.isEmpty, !ts.isEmpty else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = et
        f.dateFormat = ts.contains(".") ? "MM/dd/yyyy HH:mm:ss.SSS" : "MM/dd/yyyy HH:mm:ss"
        return f.date(from: "\(ds) \(ts)")
    }

    private final class Parser: NSObject, XMLParserDelegate {
        var items: [TradeHalt] = []
        private var cur: [String: String] = [:]
        private var text = ""
        private var inItem = false

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if name == "item" { inItem = true; cur = [:] }
            text = ""
        }
        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {}
        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "item" {
                inItem = false
                let sym = (cur["ndaq:IssueSymbol"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                if !sym.isEmpty {
                    items.append(TradeHalt(
                        symbol: sym,
                        name: (cur["ndaq:IssueName"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                        market: (cur["ndaq:Market"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                        reasonCode: (cur["ndaq:ReasonCode"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                        haltedAt: TradeHalts.date(cur["ndaq:HaltDate"] ?? "", cur["ndaq:HaltTime"] ?? ""),
                        resumptionQuoteAt: TradeHalts.date(cur["ndaq:ResumptionDate"] ?? "", cur["ndaq:ResumptionQuoteTime"] ?? ""),
                        resumptionTradeAt: TradeHalts.date(cur["ndaq:ResumptionDate"] ?? "", cur["ndaq:ResumptionTradeTime"] ?? "")))
                }
            } else if inItem, name.hasPrefix("ndaq:") {
                cur[name] = text
            }
            text = ""
        }
    }
}
