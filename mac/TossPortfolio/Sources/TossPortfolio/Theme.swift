import SwiftUI
import AppKit

/// 테마 선택(웹 ThemeToggle + themePreference): 시스템(기본) / 라이트 / 다크. 선택은 저장된다.
/// NSApp.appearance 로 적용해 창·팝오버·알림창까지 한 번에 바뀐다.
@MainActor
final class ThemeStore: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case system, light, dark
        var id: String { rawValue }
        var label: String { switch self { case .system: return "시스템"; case .light: return "라이트"; case .dark: return "다크" } }
        var icon: String { switch self { case .system: return "circle.lefthalf.filled"; case .light: return "sun.max.fill"; case .dark: return "moon.fill" } }
    }

    @Published var mode: Mode {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "theme"); apply() }
    }

    init() {
        mode = Mode(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .system
        apply()
    }

    private func apply() {
        switch mode {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

struct ThemeMenu: View {
    @EnvironmentObject var theme: ThemeStore
    var body: some View {
        Menu {
            ForEach(ThemeStore.Mode.allCases) { m in
                Button { theme.mode = m } label: { Label(m.label, systemImage: theme.mode == m ? "checkmark" : m.icon) }
            }
        } label: {
            Image(systemName: theme.mode.icon).font(.system(size: 12)).foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("테마: \(theme.mode.label)")
    }
}
