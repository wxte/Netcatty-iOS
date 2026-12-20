import SwiftUI
import NetcattyCore

struct HostsView: View {
    @Environment(Workspace.self) private var model
    @AppStorage("fontSize") private var fontSize = 13.0
    @State private var editing: Profile?
    @State private var deleting: Profile?
    @State private var query = ""

    private var results: [Profile] {
        model.profiles.filter {
            query.isEmpty || "\($0.host.name) \($0.host.user)@\($0.host.address)".localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if !model.sessions.isEmpty && query.isEmpty {
                    Section("当前会话") {
                        ForEach(model.sessions) { session in
                            Button {
                                model.selection = session.id
                                model.tab = .terminal
                            } label: {
                                HStack {
                                    Circle().fill(session.state == .online ? Color.mint : Color.secondary)
                                        .frame(width: 8, height: 8)
                                    Text(session.host.name).lineLimit(1).foregroundStyle(.primary)
                                    Spacer()
                                    Text(session.state.rawValue).foregroundStyle(.secondary).font(.caption)
                                }
                            }
                        }
                    }
                }
                if !results.isEmpty {
                    Section("我的主机") {
                        ForEach(results) { profile in
                            HStack(spacing: 12) {
                                Button {
                                    model.open(profile, fontSize: fontSize)
                                } label: {
                                    HStack(spacing: 13) {
                                        Image(systemName: "terminal.fill").font(.title3)
                                            .foregroundStyle(.clay).frame(width: 44, height: 44)
                                            .background(Color.clay.opacity(0.12), in: RoundedRectangle(cornerRadius: 13))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(profile.host.name).font(.headline).lineLimit(1)
                                            Text("\(profile.host.user)@\(profile.host.address):\(String(profile.host.port))")
                                                .font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .contentShape(Rectangle())
                                }.buttonStyle(.plain)
                                Menu {
                                    Button("编辑", systemImage: "pencil") { editing = profile }
                                    Button("删除", systemImage: "trash", role: .destructive) { deleting = profile }
                                } label: {
                                    Image(systemName: "ellipsis.circle").font(.title3).frame(width: 32, height: 40)
                                }
                            }
                        }
                    }
                }
            }
            .overlay {
                if model.profiles.isEmpty {
                    ContentUnavailableView {
                        Label("添加第一台主机", systemImage: "server.rack")
                    } description: {
                        Text("通过 SSH 打开终端，也可用 SFTP 管理文件。\n登录凭据保存在这台设备的钥匙串中。")
                    } actions: {
                        Button("添加主机", systemImage: "plus") { editing = Profile() }
                            .buttonStyle(.borderedProminent)
                    }
                } else if results.isEmpty {
                    ContentUnavailableView.search(text: query)
                }
            }
            .navigationTitle("主机")
            .searchable(text: $query, prompt: "名称、地址或用户名")
            .toolbar { Button("添加主机", systemImage: "plus") { editing = Profile() } }
            .sheet(item: $editing) { profile in HostEditor(profile: profile) }
            .alert("删除 \(deleting?.host.name ?? "")？", isPresented: Binding(get: { deleting != nil },
                    set: { if !$0 { deleting = nil } }), presenting: deleting) { profile in
                Button("删除", role: .destructive) { model.delete(profile) }
                Button("取消", role: .cancel) {}
            } message: { _ in Text("将断开该主机的会话并删除本机保存的登录凭据。") }
        }
    }
}

struct HostEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var profile: Profile
    @State private var issue: String?
    @State private var fingerprint: String?
    @State private var reset = false
    @State private var showKey = false

    private var saved: Profile? { model.profiles.first { $0.id == profile.id } }
    private var host: NetcattyCore.Host { profile.host }

    var body: some View {
        NavigationStack {
            Form {
                Section("连接") {
                    TextField("名称（可选）", text: $profile.host.label)
                    TextField("主机名或 IP", text: $profile.host.address)
                        .keyboardType(.URL)
                    HStack {
                        Text("端口")
                        Spacer()
                        TextField("22", value: $profile.host.port, format: .number.grouping(.never))
                            .multilineTextAlignment(.trailing).keyboardType(.numberPad)
                    }
                    TextField("用户名", text: $profile.host.user)
                }
                Section {
                    Picker("认证", selection: $profile.host.login) {
                        Text("密码").tag(NetcattyCore.Host.Login.password)
                        Text("Ed25519").tag(NetcattyCore.Host.Login.ed25519)
                    }.pickerStyle(.segmented)
                    if host.login == .password {
                        SecureField("密码", text: $profile.credential.secret).textContentType(.password)
                    } else {
                        if showKey || profile.credential.secret.isEmpty {
                            TextEditor(text: $profile.credential.secret)
                                .font(.caption.monospaced()).frame(minHeight: 112)
                                .onAppear { showKey = true }
                            Button("隐藏私钥") { showKey = false }.disabled(profile.credential.secret.isEmpty)
                        } else {
                            Button("编辑已保存的私钥") { showKey = true }
                        }
                        SecureField("私钥口令（如有）", text: $profile.credential.passphrase)
                    }
                } footer: {
                    Text(host.login == .password ? "登录凭据仅保存在本机钥匙串。" : "请粘贴完整的 OpenSSH 格式 Ed25519 私钥。")
                }
                if let saved, let fingerprint {
                    Section("已信任的主机指纹") {
                        Text(saved.host.endpoint).font(.caption)
                        Text(fingerprint).font(.footnote.monospaced()).textSelection(.enabled)
                        Button("重置信任", role: .destructive) { reset = true }
                    }
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(saved == nil ? "添加主机" : "编辑主机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        do { try model.save(profile); dismiss() } catch { issue = error.localizedDescription }
                    }.disabled(!host.isValid || profile.credential.secret.isEmpty)
                }
            }
            .onChange(of: host.login) { profile.credential = Credential(); showKey = false }
            .onChange(of: host.endpoint) { _, _ in
                if saved != nil { profile.credential = Credential() }
            }
            .onAppear {
                if let saved, let key: String = try? Vault.read("host:" + saved.host.endpoint) {
                    fingerprint = SSHFailure.fingerprint(key)
                }
            }
            .alert("确认重置主机指纹？", isPresented: $reset) {
                Button("重置", role: .destructive) {
                    guard let saved else { return }
                    do { try Vault.forgetKey(saved.host); fingerprint = nil }
                    catch { issue = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: { Text("该地址上的全部账号都将重新验证。请先向管理员核实新指纹。") }
        }
    }
}
