import SwiftUI
import NetcattyCore

struct QuickSwitcher: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @AppStorage("fontSize") private var fontSize = 13.0
    @State private var query = ""
    @State private var user = ""
    @State private var editing: Profile?
    @State private var plain: Profile?
    @State private var review = false

    private var destination: QuickConnect? { QuickConnect.parse(query) }
    private var username: String {
        (destination?.username ?? user).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private func matches(_ terms: [String]) -> Bool {
        query.isEmpty || terms.joined(separator: " ").localizedCaseInsensitiveContains(query)
    }
    private var sessions: [Session] {
        model.sessions.filter { matches([$0.host.name, $0.host.address, $0.host.user]) }
    }
    private var profiles: [Profile] {
        model.profiles.filter { matches([$0.host.name, $0.host.address, $0.host.user, $0.group] + $0.tags) }
    }

    private func start(_ item: Profile) {
        dismiss()
        model.open(item, fontSize: fontSize)
    }

    private func temporary(_ address: QuickConnect) {
        dismiss()
        model.quickConnect(address, user: username, fontSize: fontSize)
    }

    @ViewBuilder private var form: some View {
        Section {
            TextField("主机名、user@host 或 ssh -p 端口 主机", text: $query)
                .accessibilityIdentifier("quick.address")
                .autocorrectionDisabled().textInputAutocapitalization(.never)
                .submitLabel(.done)
            if let d = destination {
                let port = d.port ?? (d.transport == .ssh ? 22 : 23)
                LabeledContent(d.transport.rawValue.uppercased(), value: d.hostname + " · " + String(port))
                if d.transport == .ssh {
                    if let name = d.username { LabeledContent("用户名", value: name) }
                    else {
                        TextField("SSH 用户名", text: $user).autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
                Button("临时连接", systemImage: "bolt.fill") {
                    if d.transport == .telnet { review = true }
                    else { temporary(d) }
                }.disabled(d.transport == .ssh && username.isEmpty)
                Button("新建为主机", systemImage: "plus") {
                    var item = Profile()
                    item.host.address = d.hostname
                    item.host.transport = d.transport
                    item.host.port = port
                    item.host.user = d.transport == .ssh ? username : ""
                    editing = item
                }
            } else if !query.isEmpty && profiles.isEmpty && sessions.isEmpty {
                Text("请检查地址、用户名和端口，仅接受连接参数。").foregroundStyle(.secondary)
            }
        } header: { Text("快速连接") } footer: {
            Text("支持 SSH、Telnet 和 IPv6。临时连接不存主机和密码，SSH 指纹核对后会保存在本机。")
        }
    }

    var body: some View {
        NavigationStack {
            List {
                form
                if !sessions.isEmpty {
                    Section("切换会话") {
                        ForEach(sessions) { session in
                            Button {
                                model.selection = session.id
                                model.tab = .terminal
                                dismiss()
                            } label: {
                                LabeledContent(session.host.name, value: session.state.rawValue)
                            }
                        }
                    }
                }
                Section("保险库") {
                    ForEach(profiles) { p in
                        Button {
                            if p.host.transport == .telnet { plain = p } else { start(p) }
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(p.host.name).fontWeight(.medium)
                                Text((p.host.transport == .ssh ? p.host.user + "@" : "Telnet · ") + p.host.endpoint)
                                    .font(.caption.monospaced()).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    Button("添加主机", systemImage: "plus") { editing = Profile() }
                }
            }
            .navigationTitle("连接与切换").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .onAppear { if query.isEmpty { query = model.quickInput } }
            .sheet(item: $editing) { HostEditor(profile: $0) }
            .alert("连接 Telnet？", isPresented: showing($plain), presenting: plain) { item in
                Button("继续连接") { start(item) }
                Button("取消", role: .cancel) {}
            } message: { p in Text("\(p.host.endpoint) 使用明文传输。请仅在可信网络中手动登录。") }
            .alert("连接 Telnet？", isPresented: $review) {
                Button("继续连接") { if let d = destination, d.transport == .telnet { temporary(d) } }
                Button("取消", role: .cancel) {}
            } message: { Text("Telnet 使用明文传输。请仅在可信网络中手动登录。") }
        }
    }
}
