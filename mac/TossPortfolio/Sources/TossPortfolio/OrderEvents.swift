import Foundation
import SwiftUI
import UserNotifications
import AppKit

/// 주문 알림 — 접수/체결/취소를 인앱 토스트로 띄우고, 앱이 백그라운드면 맥 알림센터로도 보낸다.
/// 웹 OrderEventToasts 는 서버 자동매매 주문용 SSE 였다. 이 앱은 서버가 없으므로
/// 미체결(OPEN) 목록의 변화로 감지한다: 새로 생김=접수, 사라짐=단건 조회해 체결/취소 구분.
@MainActor
final class OrderEvents: ObservableObject {
    enum Kind { case info, fill, cancel }
    struct Item: Identifiable { let id = UUID(); let kind: Kind; let text: String }

    @Published private(set) var items: [Item] = []

    private var client: TossClient?
    private var known: [String: OpenOrder]?         // 직전 미체결 스냅샷(nil = 아직 기준 없음)
    private var localIds = Set<String>()            // 이 앱에서 낸 주문 — '접수' 알림은 생략(이미 폼 토스트가 있음)
    private var emitted = Set<String>()             // "orderId:KIND" 중복 방지
    private var notificationsReady = false

    init() {
        if case .success(let c) = TossClient.shared { client = c }
    }

    /// 번들 앱일 때만 알림 권한 요청(`swift run` 같은 비번들 실행에서는 UNUserNotificationCenter 가 크래시).
    func prepareSystemNotifications() {
        guard Bundle.main.bundleIdentifier != nil, !notificationsReady else { return }
        notificationsReady = true
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: 미체결 스냅샷 비교 (PortfolioStore 폴링마다 호출)

    func update(openOrders: [OpenOrder]) {
        let cur = Dictionary(openOrders.map { ($0.orderId, $0) }, uniquingKeysWith: { a, _ in a })
        defer { known = cur }
        guard let prev = known else { return }   // 첫 스냅샷은 기준만 잡는다(기존 주문으로 알림 폭탄 방지)

        for (id, o) in cur where prev[id] == nil && !localIds.contains(id) {
            emit(.info, "접수 · \(describe(o))", key: "\(id):NEW")
        }
        for (id, o) in prev where cur[id] == nil { Task { await resolveClosed(o) } }
    }

    // MARK: 이 앱에서 낸 주문 — 즉시 체결되는 주문은 미체결 목록에 나타나지 않으므로 직접 추적

    func trackLocal(orderId: String, summary: String) {
        guard !orderId.isEmpty else { return }
        localIds.insert(orderId)
        Task {
            for delay in [1.5, 3.0, 6.0] {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let o = try? await client?.order(id: orderId) else { continue }
                if o.status != "OPEN" && o.status != "PENDING" { report(o); return }
            }
            // 여전히 대기 중이면 이후엔 미체결 목록 diff 가 사라질 때 알려 준다.
        }
    }

    private func resolveClosed(_ prevOrder: OpenOrder) async {
        let o = (try? await client?.order(id: prevOrder.orderId)) ?? prevOrder
        report(o, fallback: prevOrder)
    }

    private func report(_ o: OpenOrder, fallback: OpenOrder? = nil) {
        let status = o.status.uppercased()
        switch status {
        case "FILLED": emit(.fill, "체결 · \(describe(o, filled: true))", key: "\(o.orderId):FILLED")
        case "CANCELED", "CANCELLED": emit(.cancel, "취소 · \(describe(o))", key: "\(o.orderId):CANCELED")
        case "PARTIALLY_FILLED": emit(.fill, "부분 체결 · \(describe(o, filled: true))", key: "\(o.orderId):PARTIAL")
        case "EXPIRED", "REJECTED": emit(.cancel, "\(OrderStats.statusLabel(o)) · \(describe(o))", key: "\(o.orderId):\(status)")
        default: break
        }
    }

    // MARK: 표시

    private func describe(_ o: OpenOrder, filled: Bool = false) -> String {
        let qty = (filled ? (o.filledQuantity ?? o.quantity) : o.quantity).map { Fmt.quantity($0) + "주" } ?? "—"
        let px: String
        if filled, let e = o.executedPrice, e > 0 { px = "@ " + Fmt.price(e) }
        else if o.orderType == "MARKET" { px = "시장가" }
        else { px = o.price.map { "@ " + Fmt.price($0) } ?? "" }
        return "\(o.symbol) \(qty) \(px) \(o.isBuy ? "매수" : "매도")"
    }

    private func emit(_ kind: Kind, _ text: String, key: String) {
        guard emitted.insert(key).inserted else { return }
        let item = Item(kind: kind, text: text)
        items.append(item)
        if items.count > 4 { items.removeFirst(items.count - 4) }
        Task { try? await Task.sleep(nanoseconds: 7_000_000_000); items.removeAll { $0.id == item.id } }

        if Bundle.main.bundleIdentifier != nil, !NSApp.isActive {
            let c = UNMutableNotificationContent()
            c.title = "Toss 포트폴리오"; c.body = text; c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }

    func dismiss(_ id: UUID) { items.removeAll { $0.id == id } }
}

/// 우상단 토스트 스택.
struct ToastStack: View {
    @EnvironmentObject var events: OrderEvents
    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            ForEach(events.items) { item in
                HStack(spacing: 8) {
                    Image(systemName: icon(item.kind)).foregroundStyle(color(item.kind))
                    Text(item.text).font(.system(size: 14)).lineLimit(2)
                    Button { events.dismiss(item.id) } label: { Image(systemName: "xmark").font(.system(size: 12)) }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12).padding(.vertical, 9)
                .background(RoundedRectangle(cornerRadius: 10).fill(.regularMaterial))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.12)))
                .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(.top, 44).padding(.trailing, 16)
        .animation(.easeOut(duration: 0.2), value: events.items.count)
        .allowsHitTesting(!events.items.isEmpty)
    }
    private func icon(_ k: OrderEvents.Kind) -> String {
        switch k { case .fill: return "checkmark.circle.fill"; case .cancel: return "xmark.circle.fill"; case .info: return "doc.text.fill" }
    }
    private func color(_ k: OrderEvents.Kind) -> Color {
        switch k { case .fill: return .green; case .cancel: return .orange; case .info: return .accentColor }
    }
}
