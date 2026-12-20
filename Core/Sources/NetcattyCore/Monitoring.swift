import Foundation
import Citadel

public enum SystemPanel: String, CaseIterable, Sendable {
    case status = "概览", processes = "进程", storage = "磁盘", containers = "Docker"
    case images = "镜像", compose = "Compose", services = "服务", tmux, caddy = "Caddy"

    var query: String {
        switch self {
        case .status: return #"""
        export LC_ALL=C
        printf 'name='; uname -snr
        printf 'uptime='; uptime
        df -Pk / | awk 'NR==2 { print "disk=" $5 }'
        if test -r /proc/stat; then
          awk '/^cpu / {print "ticks=" $2+$3+$4+$5+$6+$7+$8+$9, $5+$6; exit}' /proc/stat
          awk '$1=="MemTotal:" {t=$2} $1=="MemAvailable:" {a=$2} END {print "mem=" t,a}' /proc/meminfo
          awk -F: 'NR>2 && $1 !~ /^ *lo$/ {split($2,v," "); d+=v[1]; u+=v[9]} END {printf "net=%.0f %.0f\n", d, u}' /proc/net/dev
          awk '{print "load=" $1, $2, $3}' /proc/loadavg
        fi
        """#
        case .processes: return "if ps -eo pid= --sort=-pcpu >/dev/null 2>&1; then ps -eo pid=,pcpu=,pmem=,stat=,user=,comm= --sort=-pcpu | head -3000; else ps -o pid,user,comm | head -3000; fi"
        case .storage: return "df -hP"
        case .containers: return "docker ps -a --format '{{.ID}}  {{.Names}}  {{.Image}}  {{.Status}}'"
        case .images: return "docker image ls --format '{{.ID}}  {{.Repository}}:{{.Tag}}  {{.Size}}'"
        case .compose: return "docker compose ls"
        case .services: return "if command -v systemctl >/dev/null; then systemctl --no-pager --plain --no-legend list-units --type=service --all; else rc-status -a; fi"
        case .tmux: return "tmux list-sessions -F '#{session_name}  #{session_windows} windows  #{?session_attached,attached,detached}'"
        case .caddy: return "caddy version && caddy list-modules | head -160"
        }
    }

    public var actions: [String] {
        switch self {
        case .processes: return ["暂停", "继续", "结束"]
        case .images: return ["查看详情"]
        case .compose: return ["查看容器", "日志"]
        case .containers: return ["日志", "启动", "停止", "重启", "进入终端"]
        case .services: return ["查看状态", "启动", "停止", "重启"]
        case .tmux: return ["接入"]
        default: return []
        }
    }

    public func command(for action: String, row: String) -> String? {
        guard actions.contains(action), let first = row.split(whereSeparator: \.isWhitespace).first else { return nil }
        let name = String(first)
        guard !name.hasPrefix("-"), !name.isEmpty, name.utf8.count <= 200,
              name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || [45,46,64,95].contains($0) }) else { return nil }
        let verbs = ["启动":"start", "重启":"restart", "停止":"stop", "查看状态":"status"]
        switch self {
        case .processes:
            guard let pid = Int(name), pid > 1,
                  let signal = ["结束":"TERM", "暂停":"STOP", "继续":"CONT"][action] else { return nil }
            return "kill -\(signal) \(pid)"
        case .containers:
            guard name.count == 12, name.allSatisfy(\.isHexDigit) else { return nil }
            if action == "日志" { return "docker logs --tail 100 \(name)" }
            if action == "进入终端" { return "docker exec -it \(name) sh" }
            return verbs[action].map { "docker \($0) \(name)" }
        case .services:
            guard let verb = verbs[action] else { return nil }
            return name.hasSuffix(".service") ? "systemctl \(verb) \(name)" : "rc-service \(name) \(verb)"
        case .images:
            guard name.count == 12, name.allSatisfy(\.isHexDigit) else { return nil }
            return "docker image inspect \(name)"
        case .compose:
            guard name != "NAME" else { return nil }
            return "docker compose -p \(name) " + (action == "日志" ? "logs --tail 100" : "ps")
        case .tmux: return "tmux attach-session -t =\(name)"
        default: return nil
        }
    }
}

extension Connection {
    @available(macOS 15, *)
    public func inspect(_ panel: SystemPanel) async throws -> String {
        try Task.checkCancellation()
        let output = try await client.executeCommand(panel.query, maxResponseSize: 384_000, mergeStreams: true)
        try Task.checkCancellation()
        return String(decoding: output.readableBytesView, as: UTF8.self)
    }
}

public struct ServerReading: Identifiable, Sendable {
    public let id = UUID()
    public let time: Date
    public let name: String
    public let uptime: String
    public let load: String
    public let cpu: Double?
    public let memory: Double?
    public let disk: Double?
    public let down: Double?
    public let up: Double?
    private let ticks: [Double]
    private let counters: [Double]

    public init(_ text: String, previous: ServerReading?, time: Date = Date()) {
        self.time = time
        var values: [String: String] = [:]
        for line in text.split(separator: "\n") {
            guard let i = line.firstIndex(of: "=") else { continue }
            values[String(line[..<i])] = String(line[line.index(after: i)...])
        }
        func numbers(_ key: String) -> [Double] {
            (values[key] ?? "").split(separator: " ").compactMap { Double($0) }
        }
        name = values["name"] ?? "SSH"
        uptime = values["uptime"] ?? ""
        load = values["load"] ?? "—"
        disk = Double((values["disk"] ?? "").replacingOccurrences(of: "%", with: ""))
        let mem = numbers("mem")
        memory = mem.count == 2 && mem[0] > 0 ? (1 - mem[1] / mem[0]) * 100 : nil
        let sample = numbers("ticks")
        ticks = sample
        let net = numbers("net")
        counters = net
        if let old = previous, old.ticks.count == 2, sample.count == 2, sample[0] > old.ticks[0] {
            cpu = min(100, max(0, (1 - (sample[1] - old.ticks[1]) / (sample[0] - old.ticks[0])) * 100))
        } else { cpu = nil }
        if let old = previous, old.counters.count == 2, net.count == 2, time > old.time {
            let dt = time.timeIntervalSince(old.time)
            down = max(0, (net[0] - old.counters[0]) / dt)
            up = max(0, (net[1] - old.counters[1]) / dt)
        } else { down = nil; up = nil }
    }
}
