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
        if test -r /etc/os-release; then awk '/^PRETTY_NAME=/{sub(/^PRETTY_NAME=/,"");gsub(/"/,"");print "os=" $0;exit}' /etc/os-release; fi
        df -Pk / | awk 'NR==2 { print "disk=" $5 }'
        if test -r /proc/stat; then
          awk '/^cpu[0-9]* / {print ($1=="cpu" ? "ticks" : $1) "=" ($2+$3+$4+$5+$6+$7+$8+$9), $5+$6}' /proc/stat
          awk -F': ' '/^model name|^Hardware/{print "model=" $2;exit}' /proc/cpuinfo
          awk '$1=="SwapTotal:" {t=$2} $1=="SwapFree:" {a=$2} END {print "swap=" t,a}' /proc/meminfo
          awk '$4=="01"{n++} END {print "tcp=" n+0}' /proc/net/tcp /proc/net/tcp6 2>/dev/null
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
        case .processes: return ["详细信息", "暂停", "继续", "结束", "降低优先级"]
        case .images: return ["查看详情"]
        case .compose: return ["查看容器", "日志", "启动", "停止", "重启", "拉取镜像"]
        case .containers: return ["日志", "启动", "停止", "重启", "暂停", "继续", "进入终端"]
        case .services: return ["查看状态", "启动", "停止", "重启", "开机启动", "取消自启"]
        case .tmux: return ["接入", "窗口", "客户端"]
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
            guard let pid = Int(name), pid > 1 else { return nil }
            if action == "详细信息" { return "ps -p \(pid) -o pid,ppid,user,stat,etime,pcpu,pmem,rss,vsz,ni,comm" }
            if action == "降低优先级" { return "renice 10 -p \(pid)" }
            guard let signal = ["结束":"TERM", "暂停":"STOP", "继续":"CONT"][action] else { return nil }
            return "kill -\(signal) \(pid)"
        case .containers:
            guard name.count == 12, name.allSatisfy(\.isHexDigit) else { return nil }
            if action == "日志" { return "docker logs --tail 100 \(name)" }
            if action == "暂停" { return "docker pause \(name)" }
            if action == "继续" { return "docker unpause \(name)" }
            if action == "进入终端" { return "docker exec -it \(name) sh" }
            return verbs[action].map { "docker \($0) \(name)" }
        case .services:
            if ["开机启动", "取消自启"].contains(action) {
                let on = action == "开机启动"
                return name.hasSuffix(".service") ? "systemctl \(on ? "enable" : "disable") \(name)"
                    : "rc-update \(on ? "add" : "del") \(name) default"
            }
            guard let verb = verbs[action] else { return nil }
            return name.hasSuffix(".service") ? "systemctl \(verb) \(name)" : "rc-service \(name) \(verb)"
        case .images:
            guard name.count == 12, name.allSatisfy(\.isHexDigit) else { return nil }
            return "docker image inspect \(name)"
        case .compose:
            guard name != "NAME" else { return nil }
            let verb = verbs[action] ?? (action == "拉取镜像" ? "pull" : action == "日志" ? "logs --tail 100" : "ps")
            return "docker compose -p \(name) \(verb)"
        case .tmux:
            if action == "窗口" { return "tmux list-windows -t =\(name)" }
            if action == "客户端" { return "tmux list-clients -t =\(name)" }
            return "tmux attach-session -t =\(name)"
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
    public let operatingSystem: String?
    public let cpuModel: String?
    public let cores: [Double]
    public let memoryTotal, memoryFree, swapTotal, swapFree: Double?
    public let received, sent: Double?
    public let established: Int?
    private let samples: [[Double]]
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
            (values[key] ?? "").split(separator: " ").compactMap { Double($0) }.filter { $0.isFinite && $0 >= 0 }
        }
        operatingSystem = values["os"]
        cpuModel = values["model"]
        established = values["tcp"].flatMap { Int($0) }
        var usage = [Double](), readings = [[Double]]()
        for index in 0..<1024 {
            let ticks = numbers("cpu" + String(index))
            guard ticks.count == 2 else { break }
            readings.append(ticks)
            if let old = previous?.samples, index < old.count, ticks[0] > old[index][0] {
                usage.append(min(100, max(0, (1 - (ticks[1] - old[index][1]) / (ticks[0] - old[index][0])) * 100)))
            }
        }
        samples = readings
        cores = usage
        name = values["name"] ?? "SSH"
        uptime = values["uptime"] ?? ""
        load = values["load"] ?? "—"
        disk = Double((values["disk"] ?? "").replacingOccurrences(of: "%", with: ""))
        let mem = numbers("mem")
        memoryTotal = mem.first
        memoryFree = mem.count == 2 ? mem.last : nil
        let swap = numbers("swap")
        swapTotal = swap.first
        swapFree = swap.count == 2 ? swap.last : nil
        memory = mem.count == 2 && mem[0] > 0 ? (1 - mem[1] / mem[0]) * 100 : nil
        let sample = numbers("ticks")
        ticks = sample
        let net = numbers("net")
        received = net.first
        sent = net.count == 2 ? net.last : nil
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
