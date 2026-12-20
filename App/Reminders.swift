import ActivityKit
import UIKit
import UserNotifications
import NetcattyCore

@MainActor
final class Reminders {
    typealias Phase = NetcattyActivity.ContentState.Phase
    private var serial: Task<Void, Never>?
    private var epoch = UUID()
    private let notificationID = "catty.reply"

    var sessionID: UUID?
    var hostName: String?
    var preview: String?

    var showIsland: Bool { UserDefaults.standard.object(forKey: "island") as? Bool ?? true }
    var enabled: Bool { UserDefaults.standard.bool(forKey: "reminders") }

    func refresh(connections: Int, phase: Phase = .connected, alert: Bool = false,
                 then completion: @escaping () -> Void = {}) {
        let target = sessionID
        let name = hostName
        let snippet = preview
        let token = epoch
        let previous = serial
        serial = Task {
            await previous?.value
            defer { completion() }
            let app = UIApplication.shared
            let available = showIsland && ActivityAuthorizationInfo().areActivitiesEnabled
            let shouldShow = available && (connections > 0 || phase != .connected)
            let defaults = UserDefaults.standard
            let visibleName = defaults.bool(forKey: "island.host") ? name : nil
            let brief = defaults.bool(forKey: "island.preview") && phase == .finished ? snippet : nil
            let state = NetcattyActivity.ContentState(connections: connections, phase: phase,
                sessionID: target, hostName: visibleName, preview: brief)
            let content = ActivityContent(state: state, staleDate: Date().addingTimeInterval(600))
            var current: Activity<NetcattyActivity>?
            for activity in Activity<NetcattyActivity>.activities {
                if current == nil && shouldShow && [.active, .stale].contains(activity.activityState) {
                    current = activity
                } else {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
            }
            if current == nil, shouldShow, app.applicationState == .active {
                current = try? Activity.request(attributes: NetcattyActivity(started: Date()),
                                                content: content, pushType: nil)
            }
            let route = AlertRoute.choose(enabled: enabled && alert && epoch == token,
                                          background: app.applicationState == .background,
                                          live: current != nil)
            let title = phase == .approval ? "Catty 等你确认" : (phase == .failed ? "Catty 请求失败" : "Catty 已回答")
            switch route {
            case .activity:
                let config = AlertConfiguration(title: "\(title)", body: "打开 Netcatty 查看详情", sound: .default)
                await current?.update(content, alertConfiguration: config)
            case .notification:
                let body = UNMutableNotificationContent()
                body.title = title
                body.body = "打开 Netcatty 查看详情"
                body.sound = .default
                let request = UNNotificationRequest(identifier: notificationID, content: body, trigger: nil)
                try? await UNUserNotificationCenter.current().add(request)
                if app.applicationState == .active || epoch != token { removeNotification() }
            case .none:
                await current?.update(content)
            }
        }
    }

    func clear() {
        epoch = UUID()
        removeNotification()
    }

    private func removeNotification() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [notificationID])
        center.removeDeliveredNotifications(withIdentifiers: [notificationID])
    }
}
