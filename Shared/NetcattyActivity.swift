import ActivityKit
import Foundation

struct NetcattyActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var connections: Int
        var phase: Phase
        enum Phase: String, Codable {
            case connected = "已连接"
            case working = "处理中"
            case finished = "已回答"
            case failed = "出错了"
            var symbol: String {
                switch self {
                case .connected: return "terminal"
                case .working: return "sparkles"
                case .finished: return "checkmark.seal.fill"
                case .failed: return "exclamationmark.triangle.fill"
                }
            }
        }
    }
    var started: Date
}
