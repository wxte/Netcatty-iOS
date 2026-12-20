import ActivityKit
import Foundation

struct NetcattyActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var connections: Int
        var phase: Phase
        var sessionID: UUID?
        var hostName: String?
        var preview: String?
        var detail: String?
        var workStarted: Date?
        var destination: URL? {
            let section = phase == .connected ? "terminal" : "catty"
            return URL(string: "netcatty-ios://\(section)/" + (sessionID?.uuidString ?? "general"))
        }
        var status: String {
            switch phase {
            case .connected: return "终端已连接"
            case .working: return "Catty 处理中"
            case .approval: return "Catty 等你确认"
            case .finished: return "Catty 已回答"
            case .failed: return "Catty 请求失败"
            }
        }
        var compactStatus: String {
            switch phase {
            case .connected: return connections > 99 ? "99+" : String(connections)
            case .working: return "处理"
            case .approval: return "确认"
            case .finished: return "完成"
            case .failed: return "失败"
            }
        }
        enum Phase: String, Codable {
            case connected = "已连接"
            case working = "处理中"
            case approval = "待确认"
            case finished = "已回答"
            case failed = "出错了"
            var symbol: String {
                switch self {
                case .connected: return "terminal"
                case .working: return "sparkles"
                case .approval: return "hand.raised.fill"
                case .finished: return "checkmark.seal.fill"
                case .failed: return "exclamationmark.triangle.fill"
                }
            }
        }
    }
    var started: Date
}
