import Foundation

/// A user-selected batch is executed locally. No part of a model reply is parsed as a command.
public struct CattyWorkflow: Sendable {
    public enum Template: String, CaseIterable, Sendable {
        case health = "综合巡检", load = "性能排查", docker = "容器检查", services = "服务检查"

        public var panels: [SystemPanel] {
            switch self {
            case .health: return [.status, .storage, .processes, .services]
            case .load: return [.status, .processes, .storage]
            case .docker: return [.containers, .compose, .images, .storage]
            case .services: return [.services, .status, .processes]
            }
        }
    }

    /// Match complete requests only. For a question about how to do a check, use the model.
    public static func commonChecks(_ prompt: String) -> [SystemPanel]? {
        let normalized = prompt.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "!！。？?.~～"))
            .filter { !$0.isWhitespace }
        if ["healthcheck","checkserver","checktheserver","checkserverhealth","serverstatus",
            "巡检","综合巡检","服务器巡检","服务器状态","服务器状态怎么样","服务器运行情况"].contains(normalized) {
            return Template.health.panels
        }
        let pattern = #"^(?:麻烦|请)?(?:帮我|给我)?(?:检查|看看|看|查看|查|巡检|分析|检测|排查|诊断)(?:下|一下)?(?:这台|当前|这个|我的)?(?:服务器|主机|机器)?(?:的)?(状态|健康状况|运行情况|运行状态|健康状态|负载|性能|磁盘|磁盘空间|内存|cpu|docker|容器|服务|进程|compose)?(?:情况|使用情况|是否正常|有没有问题|有无异常|是否有问题|是否有异常|怎么样)?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: normalized, range: NSRange(normalized.startIndex..., in: normalized))
        else { return nil }
        guard let range = Range(match.range(at: 1), in: normalized) else {
            return ["服务器", "主机", "机器"].contains(where: normalized.contains) ? Template.health.panels : nil
        }
        switch normalized[range] {
        case "磁盘", "磁盘空间": return [.storage]
        case "内存", "cpu", "负载", "性能": return Template.load.panels
        case "docker", "容器": return [.containers, .compose]
        case "服务": return [.services]
        case "进程": return [.processes]
        case "compose": return [.compose]
        default: return Template.health.panels
        }
    }

    public struct Step: Equatable, Sendable {
        public let target: Int
        public let panel: SystemPanel
        public let pass: Int
        public var label: String { "主机 \(target + 1) · 第 \(pass) 次 · " + panel.rawValue }
    }

    public let steps: [Step]
    public let targetCount: Int
    public static let maximum = 24

    public init?(targetCount: Int, panels: [SystemPanel], repeatSample: Bool) {
        guard (1...6).contains(targetCount), !panels.isEmpty, Set(panels).count == panels.count,
              panels.count * targetCount * (repeatSample ? 2 : 1) <= Self.maximum else { return nil }
        self.targetCount = targetCount
        var items = [Step]()
        for pass in 1...(repeatSample ? 2 : 1) {
            for target in 0..<targetCount {
                for panel in panels { items.append(Step(target: target, panel: panel, pass: pass)) }
            }
        }
        steps = items
    }

    /// Budget each sample separately so a busy first host never truncates later hosts.
    public func collect(identities: [String], pause: @Sendable () async throws -> Void = {
        try await Task.sleep(nanoseconds: 5_000_000_000)
    }, run: @MainActor @Sendable (Step) async throws -> String?) async throws -> String {
        var results: [String] = []
        let cap = 7500 / steps.count
        var pass = 1
        for step in steps {
            try Task.checkCancellation()
            if step.pass != pass {
                try await pause()
                try Task.checkCancellation()
                pass = step.pass
            }
            let sample = try await run(step)
            try Task.checkCancellation()
            let value = sample.map { CattyPrivacy.redact(String($0.prefix(6000)), identities: identities) }
            let text = value.map { $0.isEmpty ? "无输出" : $0 } ?? "读取失败，不能据此推断状态"
            let entry = "[\(step.label)]\n" + text
            results.append(entry.count > cap ? String(entry.prefix(cap - 1)) + "…" : entry)
        }
        return results.joined(separator: "\n\n")
    }
}
