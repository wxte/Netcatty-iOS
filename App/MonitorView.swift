import SwiftUI
import Charts
import NetcattyCore
import class SwiftTerm.TerminalView

struct MonitorView: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    let session: Session
    @State private var panel = SystemPanel.status
    private var history: [ServerReading] { session.readings }
    @State private var sampleTime: Date?
    @State private var expanded = ""
    @State private var lines = [String]()
    @State private var issue: String?
    @State private var filter = ""
    @State private var refreshID = UUID()
    @State private var staged: String?
    @State private var link: Connection?
    @State private var loading = true
    @State private var ordering = 1
    @State private var descending = true
    private var detailedProcesses: Bool { (lines.first?.split(whereSeparator: \.isWhitespace).count ?? 0) >= 6 }

    private var filtered: [String] {
        let result = lines.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }
        guard panel == .processes, detailedProcesses else { return result }
        let indexed = result.map { line -> (String, String) in
            let fields = line.split(maxSplits: 5, whereSeparator: \.isWhitespace)
            return (line, fields.indices.contains(ordering) ? String(fields[ordering]) : "")
        }
        return indexed.sorted { left, right in
            if ordering < 3 {
                let a = Double(left.1) ?? 0, b = Double(right.1) ?? 0
                return descending ? a > b : a < b
            }
            return left.1.localizedStandardCompare(right.1) == (descending ? .orderedDescending : .orderedAscending)
        }.map { $0.0 }
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(SystemPanel.allCases, id: \.self) { item in
                            Button(item.rawValue) {
                                guard panel != item else { return }
                                panel = item
                                filter = ""
                                lines = []
                                issue = nil
                                refreshID = UUID()
                            }
                            .font(.subheadline.weight(.medium)).buttonStyle(.bordered)
                            .tint(item == panel ? Color.clay : Color.secondary)
                        }
                    }.padding(.horizontal).padding(.vertical, 9)
                }
                if let issue {
                    ContentUnavailableView("无法读取", systemImage: "exclamationmark.triangle", description: Text(issue))
                } else if panel == .status, let reading = history.last {
                    overview(reading)
                } else if loading {
                    Spacer(); ProgressView("正在读取…"); Spacer()
                } else { details }
            }
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(session.host.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Button("刷新", systemImage: "arrow.clockwise") { refreshID = UUID() }
                }
            }
            .task(id: refreshID) { await update() }
            .alert("填入当前终端？", isPresented: showing($staged), presenting: staged) { command in
                Button("仅填入") {
                    guard session.state == .online, let link, link === session.connection,
                          model.active === session else { issue = "目标会话已切换，请重新选择。"; return }
                    session.terminal.pasteText(command)
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            } message: { cmd in Text(verbatim: "\(session.host.endpoint)\n\n\(cmd)\n\n在终端按回车才会执行。") }
        }
    }

    private func overview(_ item: ServerReading) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(item.name).font(.headline)
                    if let os = item.operatingSystem { Text(os).font(.subheadline) }
                    Text(item.uptime).font(.caption.monospaced()).foregroundStyle(.secondary)
                    Text("平均负载   " + item.load).font(.callout.monospacedDigit())
                }
                HStack {
                    meter("CPU", item.cpu, .orange)
                    meter("内存", item.memory, .teal)
                    meter("根分区", item.disk, .indigo)
                }
                if !expanded.isEmpty { resourceDetails(item) }
                VStack(alignment: .leading, spacing: 12) {
                    Text("网络吞吐").font(.headline)
                    HStack {
                        Text("↓ " + speed(item.down)).foregroundStyle(.teal)
                        Spacer()
                        Text("↑ " + speed(item.up)).foregroundStyle(.orange)
                    }.font(.callout.monospacedDigit())
                    Chart(history) { sample in
                        if let down = sample.down {
                            LineMark(x: .value("时间", sample.time), y: .value("KB/s", down / 1024),
                                     series: .value("方向", "下载")).foregroundStyle(Color.teal)
                        }
                        if let up = sample.up {
                            LineMark(x: .value("时间", sample.time), y: .value("KB/s", up / 1024),
                                     series: .value("方向", "上传")).foregroundStyle(Color.orange)
                        }
                        if let sampleTime { RuleMark(x: .value("采样时间", sampleTime)).foregroundStyle(.secondary) }
                    }.frame(height: 156)
                    .chartXSelection(value: $sampleTime)
                    if let sampleTime, let sample = history.min(by: {
                        abs($0.time.timeIntervalSince(sampleTime)) < abs($1.time.timeIntervalSince(sampleTime))
                    }) {
                        Text("\(sample.time.formatted(date: .omitted, time: .standard))  ↓ \(speed(sample.down))  ↑ \(speed(sample.up))")
                            .font(.caption.monospacedDigit())
                    }
                    Text("累计接收 \(bytes(item.received)) · 发送 \(bytes(item.sent))")
                        .font(.caption)
                    if let tcp = item.established { Text("TCP 已建立连接 \(tcp)").font(.caption) }
                    Text("每 3 秒刷新 · Linux 资源指标 · 缺失的指标显示为 —")
                        .font(.caption).foregroundStyle(.secondary)
                }.padding().background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17))
            }.padding()
        }
    }

    private func bytes(_ count: Double?) -> String {
        guard let count, count.isFinite, count >= 0 else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(min(count, 1e18)), countStyle: .memory)
    }

    @ViewBuilder private func resourceDetails(_ item: ServerReading) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if expanded == "CPU" {
                Text(item.cpuModel ?? "CPU").font(.headline)
                if item.cores.isEmpty { Text("等待下一个采样周期").foregroundStyle(.secondary) }
                ForEach(item.cores.indices, id: \.self) { index in
                    HStack {
                        Text("CPU \(index)")
                        ProgressView(value: item.cores[index], total: 100)
                        Text(String(format: "%.1f%%", item.cores[index]))
                    }.font(.caption.monospacedDigit())
                }
            } else if expanded == "内存" {
                Text("可用 / 总量").font(.headline)
                Text("内存   \(bytes(item.memoryFree.map { $0 * 1024 })) / \(bytes(item.memoryTotal.map { $0 * 1024 }))")
                Text("Swap   \(bytes(item.swapFree.map { $0 * 1024 })) / \(bytes(item.swapTotal.map { $0 * 1024 }))")
            }
            Button(expanded == "根分区" ? "查看所有挂载分区" : "查看进程占用") {
                panel = expanded == "根分区" ? .storage : .processes
                ordering = expanded == "内存" ? 2 : 1
                descending = true
                filter = ""
                lines = []
                refreshID = UUID()
            }
        }.font(.subheadline).padding().frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
    }

    private func meter(_ label: String, _ value: Double?, _ tint: Color) -> some View {
        Button { expanded = expanded == label ? "" : label } label: {
        VStack(spacing: 9) {
            Gauge(value: min(1, max(0, (value ?? 0) / 100))) { Text(label) } currentValueLabel: {
                Text(value.map { String(format: "%.0f%%", $0) } ?? "—").font(.caption.bold())
            }.gaugeStyle(.accessoryCircularCapacity).tint(tint)
            Text(label).font(.footnote)
        }.frame(maxWidth: .infinity).padding(.vertical, 14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
        }.buttonStyle(.plain)
    }

    private func speed(_ x: Double?) -> String {
        guard let x, x.isFinite else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(min(1e16, x)), countStyle: .file) + "/s"
    }

    private var details: some View {
        VStack(spacing: 0) {
            SearchBox(text: $filter, prompt: "搜索" + panel.rawValue).padding(.horizontal)
            if panel == .processes {
                if detailedProcesses {
                    HStack {
                        Picker("排序", selection: $ordering) {
                            Text("PID").tag(0)
                            Text("CPU").tag(1)
                            Text("内存").tag(2)
                            Text("用户").tag(4)
                            Text("进程").tag(5)
                        }.pickerStyle(.segmented)
                        Button { descending.toggle() } label: { Image(systemName: descending ? "arrow.down" : "arrow.up") }
                    }.padding(.horizontal, 14)
                    Text("PID    CPU%    MEM%    状态    用户    进程").font(.caption.monospaced())
                } else { Text("PID     用户     进程").font(.caption.monospaced()) }
            }
            if panel == .tmux { Button("新建会话") { staged = "tmux new-session" }.padding(.top, 6) }
            let matches = filtered
            List {
                if matches.isEmpty { Text("暂无记录").foregroundStyle(.secondary) }
                ForEach(matches.indices, id: \.self) { index in
                    let row = matches[index]
                    Group {
                        HStack {
                            Text(verbatim: row).font(.caption.monospaced()).textSelection(.enabled)
                            Spacer()
                            if !panel.actions.isEmpty {
                                Menu {
                                    ForEach(panel.actions, id: \.self) { action in
                                        if let command = panel.command(for: action, row: row) {
                                            Button(action) { staged = command }
                                        }
                                    }
                                    Button("复制") { UIPasteboard.general.string = row }
                                } label: { Image(systemName: "ellipsis.circle") }
                            }
                        }
                    }
                }
            }.listStyle(.plain).padding(.top, 10)
        }
    }

    private func update() async {
        guard let connection = session.connection else { issue = "仅支持在线的 SSH 会话。"; return }
        link = connection
        let page = panel
        loading = true
        issue = nil
        do {
            repeat {
                let output = try await connection.inspect(page)
                try Task.checkCancellation()
                guard connection === session.connection, panel == page else { return }
                if page == .status {
                    let recent = history.filter { $0.time.timeIntervalSinceNow > -180 }
                    session.readings = Array(recent.suffix(59)) + [ServerReading(output, previous: recent.last)]
                } else { lines = output.split(whereSeparator: \.isNewline).map(String.init) }
                loading = false
                if page != .status { return }
                try await Task.sleep(for: .seconds(3))
            } while !Task.isCancelled
        } catch {
            if !Task.isCancelled { issue = "请检查连接、系统工具与当前用户权限。" }
        }
    }
}
