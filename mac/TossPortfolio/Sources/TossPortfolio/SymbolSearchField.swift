import SwiftUI

/// 종목 검색 — 티커/한글·영문명 자동완성(↑↓ Enter Esc), 포커스 시 최근 검색 칩.
/// (client/widgets/SymbolSearch.tsx)
struct SymbolSearchField: View {
    @EnvironmentObject var chart: ChartStore
    @EnvironmentObject var index: StockIndex
    @EnvironmentObject var recents: RecentSearches
    @EnvironmentObject var nav: Nav

    @State private var text = ""
    @State private var suggestions: [Stock] = []
    @State private var activeIndex = -1
    @State private var isSearching = false
    @State private var skipNext = false          // 프로그램적 텍스트 변경은 검색을 트리거하지 않는다
    @State private var searchTask: Task<Void, Never>?
    @State private var focusEpoch = 0
    @FocusState private var focused: Bool

    private var showSuggestions: Bool { focused && !suggestions.isEmpty }
    private var showRecents: Bool { focused && text.trimmingCharacters(in: .whitespaces).isEmpty && !recents.entries.isEmpty }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12)).foregroundStyle(.secondary)
            TextField("AAPL 또는 애플", text: $text)
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit { submit() }
                .onKeyPress(.downArrow) { move(1) }
                .onKeyPress(.upArrow) { move(-1) }
                .onKeyPress(.escape) {
                    if showSuggestions || showRecents { suggestions = []; focused = false; return .handled }
                    return .ignored
                }
            if isSearching { ProgressView().controlSize(.mini) }
        }
        .padding(.horizontal, 10).padding(.vertical, 7)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.07)))
        .frame(width: 200)
        .overlay(alignment: .topLeading) { dropdown.offset(y: 38) }
        .zIndex(100)
        .onChange(of: text) { _, new in
            if skipNext { skipNext = false; return }
            runSearch(new)
        }
        .onChange(of: chart.symbol) { _, s in setText(s) }
        .onChange(of: nav.focusSearchTick) { _, _ in focused = true }   // "/" 단축키
        .onAppear { setText(chart.symbol) }
        // 드롭다운 항목 클릭이 포커스 해제보다 먼저 처리되도록 목록 정리를 살짝 늦춘다
        .onChange(of: focused) { _, now in
            if now { if text.trimmingCharacters(in: .whitespaces).isEmpty { suggestions = [] } }
            else { Task { try? await Task.sleep(nanoseconds: 150_000_000); if !focused { suggestions = []; activeIndex = -1 } } }
        }
    }

    // MARK: 드롭다운

    @ViewBuilder
    private var dropdown: some View {
        if showSuggestions {
            VStack(spacing: 0) {
                ForEach(suggestions.indices, id: \.self) { i in
                    let s = suggestions[i]
                    Button { go(s.symbol, name: s.name) } label: {
                        HStack(spacing: 8) {
                            Text(s.symbol).font(.system(size: 15, weight: .bold))
                            Text(s.name).font(.system(size: 15)).lineLimit(1)
                            if s.englishName != s.name {
                                Text(s.englishName).font(.system(size: 13)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(i == activeIndex ? Color.accentColor.opacity(0.18) : .clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .frame(width: 380)
            .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        } else if showRecents {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("최근 검색").font(.system(size: 12)).foregroundStyle(.secondary)
                    Spacer()
                    Button("지우기") { recents.clear() }.buttonStyle(.plain).font(.system(size: 12)).foregroundStyle(.secondary)
                }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 70), spacing: 6)], alignment: .leading, spacing: 6) {
                    ForEach(recents.entries.prefix(10)) { e in
                        Button { go(e.symbol, name: e.name) } label: {
                            Text(e.symbol).font(.system(size: 14, weight: .semibold))
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(Capsule().fill(Color.primary.opacity(0.10)))
                        }
                        .buttonStyle(.plain).help(e.name ?? e.symbol)
                    }
                }
            }
            .padding(12).frame(width: 330)
            .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
        }
    }

    // MARK: 동작

    private func setText(_ s: String) {
        guard text != s else { return }
        searchTask?.cancel()
        skipNext = true
        text = s
        suggestions = []; activeIndex = -1; isSearching = false
    }

    /// 입력에서만 디바운스 검색(250ms) — 선택/동기화로 텍스트가 바뀔 땐 실행하지 않는다.
    private func runSearch(_ raw: String) {
        searchTask?.cancel()
        let q = raw.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { suggestions = []; activeIndex = -1; isSearching = false; return }
        isSearching = true
        searchTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            if Task.isCancelled { return }
            let found = await index.search(q)
            if Task.isCancelled { return }
            suggestions = found; activeIndex = -1; isSearching = false
        }
    }

    private func move(_ d: Int) -> KeyPress.Result {
        guard showSuggestions else { return .ignored }
        activeIndex = d > 0 ? (activeIndex + 1) % suggestions.count : (activeIndex <= 0 ? suggestions.count - 1 : activeIndex - 1)
        return .handled
    }

    private func submit() {
        if activeIndex >= 0, activeIndex < suggestions.count { let s = suggestions[activeIndex]; go(s.symbol, name: s.name); return }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        Task {
            // 티커처럼 생겼으면 그대로, 아니면 첫 후보(없으면 즉시 검색)
            if trimmed.allSatisfy({ ($0.isLetter || $0.isNumber) && $0.isASCII || ".^-".contains($0) }) { go(trimmed.uppercased(), name: index.name(for: trimmed)); return }
            var first = suggestions.first
            if first == nil { first = await index.search(trimmed, limit: 1).first }
            if let first { go(first.symbol, name: first.name) }
        }
    }

    private func go(_ symbol: String, name: String?) {
        let up = symbol.uppercased()
        searchTask?.cancel()
        recents.add(up, name: name ?? index.name(for: up))
        suggestions = []; activeIndex = -1; isSearching = false
        skipNext = true
        text = up
        focused = false
        chart.open(up)
        nav.sideTab = .order
    }
}
