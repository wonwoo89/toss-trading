import SwiftUI
import AppKit

/// 전역 키보드 단축키 (OrderForm.tsx / PortfolioSidebar.tsx / SymbolSearch.tsx 의 keydown 핸들러 포팅).
/// - 입력창(필드 에디터)에 포커스가 있으면 동작하지 않는다.
/// - 한글 입력기가 켜져 있어도 동작하도록 글자가 아닌 키 코드(물리 키)로 매핑한다.
@MainActor
final class ShortcutRouter {
    static let shared = ShortcutRouter()
    private var monitor: Any?

    // ANSI 키 코드
    private enum Key {
        static let a = 0, s = 1, w = 13, slash = 44, leftBracket = 33, rightBracket = 30
        static let digits: [Int: Int] = [18: 1, 19: 2, 20: 3, 21: 4, 23: 5, 22: 6, 26: 7, 28: 8, 25: 9]
        static let numpad: [Int: Int] = [83: 1, 84: 2, 85: 3, 86: 4, 87: 5]
    }

    func install(order: OrderModel, portfolio: PortfolioStore, chart: ChartStore, nav: Nav) {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated {
                self.handle(event, order: order, portfolio: portfolio, chart: chart, nav: nav) ? nil : event
            }
        }
    }

    private func isEditing() -> Bool {
        guard let r = NSApp.keyWindow?.firstResponder else { return false }
        if let tv = r as? NSTextView, tv.isFieldEditor || tv.isEditable { return true }
        return r is NSTextField
    }

    private func handle(_ e: NSEvent, order m: OrderModel, portfolio: PortfolioStore, chart: ChartStore, nav: Nav) -> Bool {
        if e.isARepeat { return false }
        let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
        let code = Int(e.keyCode)

        // Option + 1~9: 보유 종목 빠른 이동 (입력창 포커스 중에는 무시)
        if mods == .option, let n = Key.digits[code] {
            guard !isEditing() else { return false }
            let list = portfolio.visibleHoldings
            guard n - 1 < list.count else { return false }
            chart.open(list[n - 1].symbol)
            nav.tab = .chart; nav.sideTab = .order
            return true
        }

        guard mods.isEmpty, !isEditing(), m.pending == nil, !m.submitting else { return false }

        // "/": 종목 검색 포커스
        if code == Key.slash { nav.focusSearchTick += 1; return true }

        let holding = portfolio.holdings.first { $0.symbol.uppercased() == m.symbol }
        let calc = m.calc(buyingPower: portfolio.buyingPower, holding: holding)

        switch code {
        case Key.a:
            if m.entryMode == .profit || m.symbol.isEmpty { return false }   // 수익률 모드는 매도 전용
            m.request(side: .buy, calc: calc); return true
        case Key.s:
            if m.symbol.isEmpty { return false }
            m.request(side: .sell, calc: calc); return true
        case Key.w:
            guard m.entryMode != .amount else { return false }
            m.percent = 100; return true
        case Key.leftBracket, Key.rightBracket:
            guard m.entryMode == .price else { return false }
            let modes: [PriceMode] = [.limit, .current, .market].filter { $0 != .current || m.currentPrice != nil }
            let dir = code == Key.rightBracket ? 1 : -1
            let i = modes.firstIndex(of: m.priceMode) ?? 0
            m.selectPriceMode(modes[(i + dir + modes.count) % modes.count]); return true
        default:
            // 1~5 (숫자열·키패드): 수량 비율 1·10·25·50·100%
            if let n = Key.digits[code] ?? Key.numpad[code], n <= OrderModel.percents.count {
                guard m.entryMode != .amount else { return false }
                m.percent = OrderModel.percents[n - 1]
                m.quantityText = ""   // 비율 우선
                return true
            }
            return false
        }
    }
}

/// 단축키 도움말(웹 KeyboardShortcutsHelp) — 헤더의 버튼을 누르면 팝오버.
struct ShortcutsHelpButton: View {
    @State private var open = false
    private let items: [(String, String)] = [
        ("A", "직접 매수 실행"), ("S", "직접 매도 실행"),
        ("⌥ 1 ~ 9", "보유종목 빠른 이동"), ("1 ~ 5", "수량 1·10·25·50·100%"),
        ("W", "수량 최대(100%)"), ("[  /  ]", "가격 모드 이전 / 다음"), ("/", "종목 검색"),
    ]
    var body: some View {
        Button { open.toggle() } label: { Label("단축키", systemImage: "keyboard").font(.system(size: 12)).foregroundStyle(.secondary) }
            .buttonStyle(.plain)
            .popover(isPresented: $open, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("키보드 단축키").font(.system(size: 15, weight: .bold))
                    ForEach(items, id: \.1) { k, d in
                        HStack {
                            Text(k).font(.system(size: 14, weight: .semibold, design: .monospaced))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.12)))
                                .frame(minWidth: 70, alignment: .leading)
                            Text(d).font(.system(size: 14))
                        }
                    }
                    Text("입력창에 포커스가 없을 때 동작합니다.").font(.system(size: 12)).foregroundStyle(.secondary)
                }
                .padding(14)
            }
    }
}
