import Foundation
import SwiftUI

struct Stock: Codable, Identifiable, Equatable {
    let symbol: String
    let name: String
    let englishName: String
    let market: String
    let currency: String
    var id: String { symbol }
}

/// server/lib/stock-search.ts 포팅 — 인기 티커 인덱스(토스 /stocks 200개씩 배치 조회)를 만들어 한글/영문명·티커로 검색.
/// 조회 결과는 디스크에 캐시해 실행할 때마다 다시 받지 않는다(7일 후 갱신).
@MainActor
final class StockIndex: ObservableObject {
    @Published private(set) var stocks: [String: Stock] = [:]
    @Published private(set) var isWarming = false

    private var client: TossClient?
    private let batchSize = 200
    private static let maxAge: TimeInterval = 7 * 86_400

    private static var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("TossPortfolio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("stocks.json")
    }

    init() {
        if case .success(let c) = TossClient.shared { client = c }
        loadCache()
    }

    func name(for symbol: String) -> String? { stocks[symbol.uppercased()]?.name }

    // MARK: Warm-up

    private func loadCache() {
        guard let data = try? Data(contentsOf: Self.cacheURL),
              let list = try? JSONDecoder().decode([Stock].self, from: data) else { return }
        stocks = Dictionary(list.map { ($0.symbol, $0) }, uniquingKeysWith: { a, _ in a })
    }

    private func saveCache() {
        if let data = try? JSONEncoder().encode(Array(stocks.values)) { try? data.write(to: Self.cacheURL, options: .atomic) }
    }

    private var cacheIsFresh: Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: Self.cacheURL.path),
              let date = attrs[.modificationDate] as? Date else { return false }
        return Date().timeIntervalSince(date) < Self.maxAge
    }

    /// 캐시가 없거나 오래됐을 때만 네트워크로 인덱스를 만든다.
    func warmUpIfNeeded() async {
        guard let client, !isWarming, stocks.isEmpty || !cacheIsFresh else { return }
        isWarming = true
        defer { isWarming = false }
        let symbols = StockSymbols.popular
        var built: [String: Stock] = stocks
        var i = 0
        while i < symbols.count {
            let batch = Array(symbols[i..<min(i + batchSize, symbols.count)])
            if let fetched = try? await client.stocks(symbols: batch) { for s in fetched { built[s.symbol] = s } }
            i += batchSize
        }
        stocks = built
        saveCache()
    }

    /// 인덱스(인기 티커 200개)에 없는 종목의 한글명을 한 번에 조회해 채운다(최근 목록용).
    func resolveMissing(_ symbols: [String]) async {
        let missing = Array(Set(symbols.map { $0.uppercased() }.filter { stocks[$0] == nil }))
        guard !missing.isEmpty, let client else { return }
        guard let fetched = try? await client.stocks(symbols: missing), !fetched.isEmpty else { return }
        for st in fetched { stocks[st.symbol] = st }
        saveCache()
    }

    // MARK: Search

    private func looksLikeTicker(_ q: String) -> Bool {
        !q.isEmpty && q.allSatisfy { $0.isLetter && $0.isASCII || $0.isNumber && $0.isASCII || ".^-".contains($0) }
    }

    private func score(_ s: Stock, _ query: String) -> Int {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return 0 }
        let qUp = q.uppercased(), qLow = q.lowercased()
        let sym = s.symbol.uppercased(), eng = s.englishName.lowercased()
        if sym == qUp { return 1000 }
        if s.name == q { return 950 }
        if eng == qLow { return 900 }
        if sym.hasPrefix(qUp) && looksLikeTicker(q) { return 850 }
        if s.name.hasPrefix(q) { return 800 }
        if eng.hasPrefix(qLow) { return 750 }
        if s.name.contains(q) { return 600 }
        if eng.contains(qLow) { return 500 }
        if sym.contains(qUp) && looksLikeTicker(q) { return 400 }
        return 0
    }

    func search(_ query: String, limit: Int = 12) async -> [Stock] {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return [] }
        var scored = stocks.values.compactMap { s -> (Stock, Int)? in
            let sc = score(s, q); return sc > 0 ? (s, sc) : nil
        }
        // 인덱스에 없는 티커는 직접 조회(웹 lookupTickerDirect)
        if scored.isEmpty, looksLikeTicker(q), let client,
           let direct = (try? await client.stocks(symbols: [q.uppercased()]))?.first {
            stocks[direct.symbol] = direct
            saveCache()
            return [direct]
        }
        scored.sort { $0.1 != $1.1 ? $0.1 > $1.1 : $0.0.symbol < $1.0.symbol }
        return Array(scored.prefix(limit).map(\.0))
    }
}

// MARK: - 최근 검색 (recentSearchPreference.ts)

struct RecentSearch: Codable, Identifiable, Equatable {
    let symbol: String
    var name: String?
    var id: String { symbol }
}

@MainActor
final class RecentSearches: ObservableObject {
    @Published private(set) var entries: [RecentSearch]
    private static let key = "recentSearches"
    private static let maxEntries = 100

    init() {
        let data = UserDefaults.standard.data(forKey: Self.key)
        entries = data.flatMap { try? JSONDecoder().decode([RecentSearch].self, from: $0) } ?? []
    }

    /// 같은 심볼은 맨 앞으로 이동, 최대 100개(검색창 칩은 앞 10개만 표시). 이름 없이 재기록되면 기존 이름을 보존.
    func add(_ symbol: String, name: String? = nil) {
        let up = symbol.uppercased()
        let prev = entries.first { $0.symbol == up }
        entries = Array(([RecentSearch(symbol: up, name: name ?? prev?.name)] + entries.filter { $0.symbol != up }).prefix(Self.maxEntries))
        save()
    }

    func remove(_ symbol: String) { entries.removeAll { $0.symbol == symbol.uppercased() }; save() }

    func clear() { entries = []; save() }

    private func save() {
        if let d = try? JSONEncoder().encode(entries) { UserDefaults.standard.set(d, forKey: Self.key) }
    }
}
