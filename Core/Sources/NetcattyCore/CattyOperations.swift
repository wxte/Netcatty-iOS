import Foundation
import Citadel

public enum CattyMode: String, CaseIterable, Codable, Sendable {
    case suggest = "仅建议"
    case confirm = "每步确认"
    case readOnly = "只读自动"
    case automatic = "自动"

    public var permitsChanges: Bool { self == .confirm || self == .automatic }
    public func requiresApproval(_ operation: CattyOperation) -> Bool {
        self == .confirm || self == .suggest || operation.isChange
    }
}

public enum CattyOperation: Sendable, Equatable {
    case inspect(SystemPanel)
    case diagnostic(CattyDiagnostic)
    case restartContainer(String)

    public var isChange: Bool {
        if case .restartContainer = self { return true }
        return false
    }

    public var title: String {
        switch self {
        case .inspect(let panel): return "读取" + panel.rawValue
        case .diagnostic(let query): return query.title
        case .restartContainer(let id): return "重启 Docker 容器 " + id
        }
    }

    static let panels: [String: SystemPanel] = [
        "overview": .status, "disk": .storage, "processes": .processes,
        "containers": .containers, "services": .services, "images": .images,
        "tmux": .tmux, "compose": .compose, "caddy": .caddy
    ]

    static func validID(_ value: String) -> Bool {
        value.utf8.count == 12 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func parse(_ function: [String: Any], mode: CattyMode, known: Set<String>) -> Self? {
        guard mode != .suggest, let raw = function["arguments"] as? String, raw.utf8.count < 1024,
              let args = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: String],
              args.count == 1 else { return nil }
        switch function["name"] as? String {
        case "inspect":
            guard let key = args["panel"], let panel = panels[key] else { return nil }
            return .inspect(panel)
        case "terminal_execute":
            guard let text = args["command"], let query = CattyDiagnostic(text, observed: known) else { return nil }
            return .diagnostic(query)
        case "restart_container":
            guard mode.permitsChanges, let id = args["id"], validID(id), known.contains(id) else { return nil }
            return .restartContainer(id)
        default: return nil
        }
    }

    static func tools(_ mode: CattyMode) -> [[String: Any]] {
        func define(_ name: String, _ description: String, _ key: String, _ spec: [String: Any]) -> [String: Any] {
            let schema: [String: Any] = ["type": "object", "properties": [key: spec],
                                         "required": [key], "additionalProperties": false]
            let function: [String: Any] = ["name": name, "description": description, "parameters": schema]
            return ["type": "function", "function": function]
        }
        guard mode != .suggest else { return [] }
        var tools = [define("inspect", "读取服务器的一个面板。", "panel",
                            ["type": "string", "enum": panels.keys.sorted()])]
        tools.append(define("terminal_execute", CattyDiagnostic.description, "command", ["type": "string"]))
        if mode.permitsChanges {
            tools.append(define("restart_container", "仅当用户明确要求重启指定容器时，在本轮读取容器列表后申请确认。", "id",
                                ["type": "string", "pattern": "^[a-f0-9]{12}$"]))
        }
        return tools
    }
}

extension Connection {
    @available(macOS 15, *)
    public func performCatty(_ operation: CattyOperation, timeout: Int = 30) async throws -> String {
        try Task.checkCancellation()
        let command: String
        let limit: Int
        switch operation {
        case let .inspect(panel):
            guard CattyOperation.panels.values.contains(panel) else { throw CattyError.invalidReply }
            command = panel.query
            limit = 384_000
        case let .diagnostic(query):
            command = query.command
            limit = 384_000
        case let .restartContainer(id):
            guard CattyOperation.validID(id),
                  let restart = SystemPanel.containers.command(for: "重启", row: id) else { throw CattyError.invalidReply }
            command = restart
            limit = 8192
        }
        do {
            let result = try await client.executeBoundedCommand(command, maxResponseSize: limit, timeout: timeout)
            try Task.checkCancellation()
            return "退出码：\(result.exitCode)\n" + String(decoding: result.output.readableBytesView, as: UTF8.self)
        } catch {
            try Task.checkCancellation()
            if (error as? URLError)?.code == .timedOut { throw CattyError.timeout }
            throw error
        }
    }
}

public struct CattyStep: Identifiable, Codable, Sendable {
    public enum State: String, Codable, Sendable {
        case confirming = "待确认", running = "执行中", done = "完成", declined = "已拒绝", failed = "失败", stopped = "已停止"
    }
    public let id: UUID
    public let title: String
    public var state: State
    public var preview: String?
    public var command: String?
    public var changesServer: Bool
    public init(_ op: CattyOperation, confirming: Bool, label: String? = nil) {
        id = UUID()
        title = label ?? op.title
        state = confirming ? .confirming : .running
        changesServer = op.isChange
        switch op {
        case let .diagnostic(value): command = value.command
        case let .inspect(panel): command = panel.query
        case let .restartContainer(id): command = SystemPanel.containers.command(for: "重启", row: id)
        }
    }
}

public enum CattyPrivacy {
    /// Best effort only. Never include an unreviewed terminal snapshot.
    public static func redact(_ text: String, identities: [String] = []) -> String {
        var result = text
        for pattern in [
            #"(?s)-----BEGIN [^-\n]*PRIVATE KEY-----.*?(?:-----END [^-\n]*PRIVATE KEY-----|\z)"#,
            #"(?i)\b(?:bearer|basic)\s+[^\s,;]+"#,
            #"(?i)\b(?:password|passwd|token|secret|api[_-]?key|access[_-]?key)["']?\s*[=:]\s*(?:"[^"]*"|'[^']*'|[^\s,;]+)"#,
            #"\b(?:sk-[A-Za-z0-9_-]{12,}|gh[pousr]_[A-Za-z0-9_]{16,}|github_pat_[A-Za-z0-9_]{16,})\b"#,
            #"\b(?:\d{1,3}\.){3}\d{1,3}\b"#
        ] {
            result = result.replacingOccurrences(of: pattern, with: "[REDACTED]", options: .regularExpression)
        }
        for value in identities.filter({ !$0.isEmpty }).sorted(by: { $0.count > $1.count }) {
            result = result.replacingOccurrences(of: value, with: "[HOST]", options: .caseInsensitive)
        }
        return result
    }
}
