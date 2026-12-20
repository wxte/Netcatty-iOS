import ActivityKit
import UIKit
import UserNotifications
import NetcattyCore

@MainActor
final class Reminders: NSObject, UNUserNotificationCenterDelegate {
    typealias Phase = NetcattyActivity.ContentState.Phase
    private struct Event: Equatable {
        let session: UUID?
        let phase: Phase
        let step: String?
    }
    private var event: Event?
    private var announced = false
    private var workStarted: Date?
    private var serial: Task<Void, Never>?
    private var epoch = UUID()
    private nonisolated static let notificationID = "catty.reply"

    var sessionID: UUID?
    var hostName: String?
    var preview: String?
    var detail: String?
    var onOpen: ((URL) -> Void)?

    override init() {
        super.init()
        UNUserNotificationCenter.current().delegate = self
    }

    var showIsland: Bool { UserDefaults.standard.object(forKey: "island") as? Bool ?? true }
    var enabled: Bool { UserDefaults.standard.bool(forKey: "reminders") }

    func showStep(_ number: Int, operation: CattyOperation) {
        // Only enum labels may appear here. Operation titles can include a container ID.
        let label: String
        switch operation {
        case .inspect(let panel): label = panel == .storage ? "磁盘空间" : panel.rawValue
        case .diagnostic(let query): label = query.title
        case .restartContainer: label = "重启容器"
        }
        detail = "第 \(number) 步 · " + label
    }

    // Bound bytes as well as displayed characters, even for long combining sequences.
    private func line(_ value: String?, limit: Int) -> String? {
        guard let value else { return nil }
        let normalized = value.prefix(limit).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !normalized.isEmpty, normalized.utf8.count <= limit * 4,
              normalized.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        return normalized
    }

    func refresh(connections: Int, phase: Phase = .connected, alert: Bool = false,
                 then completion: @escaping () -> Void = {}) {
        if phase != .working && phase != .approval {
            detail = nil
            workStarted = nil
        } else if workStarted == nil || event?.session != sessionID {
            workStarted = Date()
        }
        let next = Event(session: sessionID, phase: phase, step: line(detail, limit: 48))
        if event != next {
            if announced { removeNotification() }
            event = next
            epoch = UUID()
            announced = false
        }
        let name = line(hostName, limit: 40)
        let snippet = phase == .finished ? line(preview, limit: 120) : nil
        let token = epoch
        let previous = serial
        serial = Task {
            await previous?.value
            defer { completion() }
            guard epoch == token else { return }
            let app = UIApplication.shared
            let available = showIsland && ActivityAuthorizationInfo().areActivitiesEnabled
            let shouldShow = available && (connections > 0 || phase != .connected)
            var current: Activity<NetcattyActivity>?
            for activity in Activity<NetcattyActivity>.activities {
                if current == nil && shouldShow && [.active, .stale].contains(activity.activityState) {
                    current = activity
                } else {
                    await activity.end(nil, dismissalPolicy: .immediate)
                    guard epoch == token else { return }
                }
            }
            let defaults = UserDefaults.standard
            let state = NetcattyActivity.ContentState(connections: connections, phase: phase,
                sessionID: next.session, hostName: defaults.bool(forKey: "island.host") ? name : nil,
                preview: defaults.bool(forKey: "island.preview") ? snippet : nil,
                detail: next.step, workStarted: workStarted)
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
            if current == nil, shouldShow, app.applicationState == .active {
                current = try? Activity.request(attributes: NetcattyActivity(started: Date()),
                                                content: content, pushType: nil)
            }
            let mayAlert = alert && !announced && [.approval, .finished, .failed].contains(phase)
            let route = AlertRoute.choose(enabled: enabled && mayAlert,
                                          background: app.applicationState == .background,
                                          live: current != nil)
            switch route {
            case .activity:
                announced = true
                let config = AlertConfiguration(title: "\(state.status)", body: "打开 Netcatty 查看详情", sound: .default)
                await current?.update(content, alertConfiguration: config)
            case .notification:
                announced = true
                let body = UNMutableNotificationContent()
                body.title = state.status
                body.body = "打开 Netcatty 查看详情"
                body.sound = .default
                body.userInfo = ["session": next.session?.uuidString ?? "general"]
                let request = UNNotificationRequest(identifier: Self.notificationID, content: body, trigger: nil)
                do { try await UNUserNotificationCenter.current().add(request) }
                catch { if epoch == token { announced = false } }
                if app.applicationState == .active || epoch != token { removeNotification() }
            case .none:
                guard let current else { return }
                let last = current.content
                if last.state != state || current.activityState == .stale ||
                    (last.staleDate?.timeIntervalSinceNow ?? 0) < 300 {
                    await current.update(content)
                }
            }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        let request = response.notification.request
        guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
              request.identifier == Self.notificationID,
              let session = request.content.userInfo["session"] as? String,
              session == "general" || UUID(uuidString: session)?.uuidString == session,
              let url = URL(string: "netcatty-ios://catty/" + session) else { return }
        await MainActor.run { self.onOpen?(url) }
    }

    func clear() {
        epoch = UUID()
        removeNotification()
    }

    private func removeNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.notificationID])
        center.removeDeliveredNotifications(withIdentifiers: [Self.notificationID])
    }
}
