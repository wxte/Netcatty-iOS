import Foundation

/// Validated, non-interactive operations on the connected machine. Model text is
/// parsed into a supported form before any command string is constructed.
public struct CattyDiagnostic: Sendable, Equatable {
    public let command: String
    public let title: String

    static let description = """
    在当前已授权主机执行一条诊断命令。可选 uptime、date -u、nproc、free -h、df -h、df -i、df -h /、lsblk、\
    vmstat 1 3、iostat -xz 1 2、mpstat 1 2、cat /proc/loadavg、cat /proc/meminfo、cat /proc/pressure/cpu、\
    cat /proc/pressure/memory、cat /proc/pressure/io、ps -eo pid,pcpu,pmem,comm --sort=-pcpu（也可按 -pmem 排序）、\
    ps -p PID（从 processes 获取 PID）、systemctl --failed、systemctl is-active UNIT、systemctl show UNIT（从 services 获取 .service 名）、\
    docker stats --no-stream、docker stats --no-stream ID（先查 containers）、docker system df、docker compose ls。\
    可选末尾 | head -n N 或 | tail -n N，1 到 100。需要其他信息可用 inspect。禁止其他命令或脚本。
    """

    private static let literals: [String: (String, String)] = [
        "uptime": ("uptime", "负载与运行时间"),
        "date": ("date", "系统时间"), "date -u": ("date -u", "系统时间"),
        "nproc": ("nproc", "处理器数量"),
        "lsblk": ("lsblk -o NAME,TYPE,SIZE,FSTYPE,MOUNTPOINT", "磁盘与挂载点"),
        "cat /proc/loadavg": ("cat /proc/loadavg", "平均负载"),
        "cat /proc/meminfo": ("cat /proc/meminfo", "内存明细"),
        "cat /proc/pressure/cpu": ("cat /proc/pressure/cpu", "CPU 压力"),
        "cat /proc/pressure/memory": ("cat /proc/pressure/memory", "内存压力"),
        "cat /proc/pressure/io": ("cat /proc/pressure/io", "I/O 压力"),
        "docker system df": ("docker system df", "Docker 磁盘占用"),
        "docker compose ls": ("docker compose ls", "Compose 项目"),
        "systemctl --failed": ("systemctl --no-pager --failed --type=service --no-legend", "异常服务"),
        "systemctl --failed --no-pager": ("systemctl --no-pager --failed --type=service --no-legend", "异常服务"),
        "rc-status -a": ("rc-status -a", "OpenRC 服务")
    ]

    private static func number(_ word: String, upTo upper: Int) -> Int? {
        guard let n = Int(word), (1...upper).contains(n), String(n) == word else { return nil }
        return n
    }

    init?(_ source: String, observed: Set<String>) {
        guard source.utf8.count <= 240, source.utf8.allSatisfy({ (32...126).contains($0) }) else { return nil }
        let parts = source.components(separatedBy: "|")
        guard (1...2).contains(parts.count) else { return nil }
        let words = parts[0].split(separator: " ").map(String.init)
        guard let program = words.first else { return nil }
        var suffix = ""
        if parts.count == 2 {
            let filter = parts[1].split(separator: " ").map(String.init)
            guard let operation = filter.first, ["head","tail"].contains(operation) else { return nil }
            if filter.count == 1 { suffix = " | " + operation + " -n 10" }
            else {
                guard filter.count == 2 || (filter.count == 3 && filter[1] == "-n"),
                      let raw = filter.last, let n = Self.number(raw.hasPrefix("-") ? String(raw.dropFirst()) : raw,
                                                                upTo: 100) else { return nil }
                suffix = " | " + operation + " -n " + String(n)
            }
        }
        let normalized = words.joined(separator: " ")
        if let (line, label) = Self.literals[normalized] {
            command = line + suffix
            title = label
            return
        }
        var line: String
        switch program {
        case "df":
            let args = Array(words.dropFirst())
            guard args.count <= 2, args.isEmpty || ["-h", "-i", "-ih", "-hi", "-hP", "-P", "-k", "-T", "-hT", "/"].contains(args[0]),
                  args.count != 2 || args[1] == "/" else { return nil }
            line = normalized
            title = "文件系统使用量"
        case "free":
            guard ["free", "free -h", "free -m", "free -g", "free -b"].contains(normalized) else { return nil }
            line = normalized
            title = "内存与交换空间"
        case "vmstat", "mpstat", "iostat":
            var args = Array(words.dropFirst())
            line = program
            if program == "iostat", let flags = args.first, ["-x", "-xz", "-dx"].contains(flags) {
                line += " " + flags
                args.removeFirst()
            }
            if !args.isEmpty {
                guard args.count == 2, let interval = Self.number(args[0], upTo: 3),
                      let count = Self.number(args[1], upTo: 5) else { return nil }
                line += " \(interval) \(count)"
            }
            title = program == "iostat" ? "磁盘 I/O 采样" : "系统资源采样"
        case "ps":
            if words.count == 3, words[1] == "-p", let pid = Self.number(words[2], upTo: 4_194_304),
               observed.contains("pid:\(pid)") {
                line = "ps -p \(pid) -o pid,ppid,stat,etime,pcpu,pmem,rss,vsz,ni,comm"
                title = "进程资源详情"
            } else {
                guard words.count == 4, words[1] == "-eo",
                      ["pid,pcpu,pmem,comm", "pid,%cpu,%mem,comm", "pid,comm,%cpu,%mem"].contains(words[2]),
                      ["--sort=-pcpu","--sort=-pmem","--sort=-%cpu","--sort=-%mem"].contains(words[3]) else { return nil }
                let cpu = words[3].hasSuffix("cpu")
                line = "ps -eo pid,pcpu,pmem,comm --sort=" + (cpu ? "-pcpu" : "-pmem")
                title = cpu ? "进程 CPU 排序" : "进程内存排序"
                if suffix.isEmpty { suffix = " | head -n 30" }
            }
        case "systemctl":
            guard words.count == 3, ["is-active", "show"].contains(words[1]),
                  words[2].first?.isLetter == true, words[2].hasSuffix(".service"),
                  observed.contains("unit:" + words[2]),
                  words[2].allSatisfy({ $0.isLetter || $0.isNumber || "._@-".contains($0) }) else { return nil }
            line = words[1] == "show" ?
                "systemctl show --no-pager --property=ActiveState,SubState,Result,NRestarts,MemoryCurrent,CPUUsageNSec " + words[2] :
                "systemctl is-active " + words[2]
            title = "服务运行状态"
        case "docker":
            guard (3...4).contains(words.count), words[1] == "stats", words[2] == "--no-stream" else { return nil }
            line = "docker stats --no-stream --format '{{.ID}} {{.CPUPerc}} {{.MemUsage}} {{.MemPerc}} {{.BlockIO}} {{.PIDs}}'"
            if words.count == 4 {
                guard CattyOperation.validID(words[3]), observed.contains(words[3]) else { return nil }
                line += " " + words[3]
            }
            title = "容器资源采样"
        default: return nil
        }
        command = line + suffix
    }
}
