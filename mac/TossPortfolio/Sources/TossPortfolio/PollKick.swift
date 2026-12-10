import AppKit

/// 앱이 다시 활성화되거나 맥이 잠자기에서 깨어나면 폴링 체인을 즉시 재시작시키는 알림(웹 useChartCandles 의 복귀 워치독에 대응).
/// 백그라운드/절전 중 멈춘 요청이나 늘어진 sleep 때문에 갱신이 끊긴 채 남지 않게 한다.
enum PollKick {
    static let name = Notification.Name("TossPortfolio.pollKick")

    @MainActor static func install() {
        let post = { NotificationCenter.default.post(name: name, object: nil) }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in post() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in post() }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { _ in post() }
    }
}
