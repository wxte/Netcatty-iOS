import SwiftUI
import NetcattyCore

struct NetcattyMark: View {
    var body: some View {
        HStack(spacing: 7) {
            Image("BrandMark").resizable().scaledToFit().frame(width: 42, height: 42)
                .accessibilityHidden(true)
            Text("Netcatty").font(.system(.title2, design: .rounded, weight: .black)).italic()
        }
    }
}

struct VaultMenu: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var monitor: Session?
    @State private var forwarding: Session?
    private var sources: [Session] { model.sessions.filter { $0.state == .online && $0.connection != nil } }

    private func page(_ tab: Workspace.Tab) {
        model.tab = tab
        dismiss()
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button { page(.hosts) } label: {
                        LabeledContent { Text("\(model.profiles.count)") } label: { Label("主机", systemImage: "square.grid.2x2") }
                    }
                    NavigationLink { GroupManager() } label: { Label("分组", systemImage: "folder") }
                    NavigationLink { KeyRingView() } label: { Label("密钥", systemImage: "key") }
                    NavigationLink { ProxyManager() } label: { Label("代理", systemImage: "arrow.triangle.swap") }
                    NavigationLink { TrustedHosts() } label: { Label("已知主机", systemImage: "checkmark.shield") }
                    NavigationLink { DesktopItems() } label: { Label("共享身份与脚本", systemImage: "person.text.rectangle") }
                    Button("命令片段", systemImage: "chevron.left.forwardslash.chevron.right") { page(.snippets) }
                    NavigationLink { VaultNotes() } label: { Label("笔记", systemImage: "note.text") }
                        .accessibilityIdentifier("vault.notes")
                } header: { Text("保险库") }
                Section {
                    Button("终端", systemImage: "terminal") { page(.terminal) }
                    Button("SFTP 文件管理", systemImage: "folder.badge.gearshape") { page(.files) }
                    Menu {
                        ForEach(sources) { item in Button(item.host.name) { monitor = item } }
                    } label: { Label("监控", systemImage: "gauge.with.dots.needle.50percent") }.disabled(sources.isEmpty)
                    Menu {
                        ForEach(sources) { item in Button(item.host.name) { forwarding = item } }
                    } label: { Label("端口转发", systemImage: "arrow.triangle.branch") }.disabled(sources.isEmpty)
                    NavigationLink { ConnectionEvents() } label: { Label("连接日志", systemImage: "waveform.path.ecg") }
                } header: { Text("工作区") } footer: {
                    if sources.isEmpty { Text("SSH 连接后可选择会话，打开监控或端口转发。") }
                }
                Section {
                    NavigationLink { CloudView() } label: { Label("云同步", systemImage: "icloud") }
                    NavigationLink { ArchiveView() } label: { Label("导入与备份", systemImage: "archivebox") }
                    Button("设置", systemImage: "gearshape") { page(.settings) }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { NetcattyMark() }
                ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } }
            }
            .sheet(item: $monitor) { MonitorView(session: $0) }
            .sheet(item: $forwarding) { ForwardView(session: $0) }
        }
    }
}

private struct DesktopItems: View {
    @Environment(Workspace.self) private var model
    var body: some View {
        List {
            Section("共享身份") {
                if model.shelf.identities.isEmpty { Text("暂无桌面版共享身份").foregroundStyle(.secondary) }
                ForEach(model.shelf.identities) { item in
                    VStack(alignment: .leading) {
                        Text(item.name)
                        Text([item.username, item.authMethod].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                if model.shelf.desktopScripts.isEmpty { Text("暂无桌面版脚本").foregroundStyle(.secondary) }
                ForEach(model.shelf.desktopScripts) { item in
                    VStack(alignment: .leading) {
                        Text(item.name)
                        Text([item.group, item.language].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: { Text("脚本") } footer: {
                Text("通过导入或云同步读取。共享身份供关联主机登录，脚本保留在保险库中。请在桌面版编辑或运行。")
            }
        }.navigationTitle("共享身份与脚本").navigationBarTitleDisplayMode(.inline)
    }
}

private struct TrustedHosts: View {
    @Environment(Workspace.self) private var model
    @State private var records = [NetcattyCore.Host]()
    @State private var keys = [String: String]()
    @State private var removing: NetcattyCore.Host?
    @State private var message: String?

    private func refresh() {
        do {
            var known = [String: String](), hosts = [NetcattyCore.Host]()
            for host in model.profiles.map(\.host) + model.sessions.map(\.host) where host.transport == .ssh {
                if known[host.endpoint] == nil, let key: String = try Vault.read("host:" + host.endpoint) {
                    known[host.endpoint] = key
                    hosts.append(host)
                }
            }
            records = hosts
            keys = known
        } catch { message = error.localizedDescription }
    }

    var body: some View {
        List {
            Section {
                if let message { Text(message).foregroundStyle(.red) }
                if records.isEmpty { Text("尚无已信任的主机").foregroundStyle(.secondary) }
                ForEach(records) { host in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(host.endpoint).bold()
                        Text(SSHFailure.fingerprint(keys[host.endpoint] ?? ""))
                            .font(.caption.monospaced()).textSelection(.enabled)
                    }.swipeActions { Button("忘记", role: .destructive) { removing = host } }
                }
            } footer: { Text("列出保险库和当前会话对应的本机 SSH 指纹。左滑可忘记，重连时请重新核对。") }
        }
        .navigationTitle("已知主机").navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
        .alert("忘记主机指纹？", isPresented: showing($removing), presenting: removing) { host in
            Button("忘记", role: .destructive) {
                do {
                    let value: String? = try Vault.read("host:" + host.endpoint)
                    if value == keys[host.endpoint] { try Vault.forgetKey(host) }
                    refresh()
                } catch { message = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: { Text($0.endpoint) }
    }
}

struct ConnectionEvent: Identifiable {
    let id = UUID()
    let date = Date()
    let name: String
    let status: String
}

private struct ConnectionEvents: View {
    @Environment(Workspace.self) private var model
    var body: some View {
        List {
            Section {
                if model.events.isEmpty { Text("暂无连接记录").foregroundStyle(.secondary) }
                ForEach(model.events) { item in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).fontWeight(.medium)
                        Text(item.date.formatted(date: .omitted, time: .standard) + " · " + item.status)
                            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
            } footer: { Text("仅记录本次运行中最近 100 次会话状态变化，不记录命令或终端内容。") }
        }
        .navigationTitle("连接日志").navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("清空") { model.events = [] }.disabled(model.events.isEmpty) }
    }
}
