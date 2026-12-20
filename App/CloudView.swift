import SwiftUI
import NetcattyCore

struct CloudSettings: Codable {
    var service = RemoteBackup()
    var password = ""
    var automatic = false
    var device = UUID()
    var lastSuccess: Date?
    var version: Int?

    func sameTarget(_ other: CloudSettings) -> Bool {
        let a = service, b = other.service
        return a.provider == b.provider && a.endpoint == b.endpoint && a.username == b.username &&
            a.record == b.record && a.region == b.region
    }
}

@Observable @MainActor
final class CloudCoordinator {
    private(set) var settings: CloudSettings?
    private(set) var busy = false
    private(set) var message = ""
    private(set) var failure = false
    private(set) var conflict = false
    @ObservationIgnored private var conflictSnapshot: (Data?, Int)?
    @ObservationIgnored private var scheduled: Task<Void, Never>?
    @ObservationIgnored private var periodic: Task<Void, Never>?
    private var active = false
    private var readSettings = false
    private let account = "sync.settings"

    func foreground(_ model: Workspace) {
        active = true
        if !readSettings {
            do {
                settings = try Vault.read(account)
                readSettings = true
            } catch { show(error); return }
        }
        schedule(model, delay: 1)
        restartTimer(model)
    }

    func pause() {
        active = false
        periodic?.cancel()
        scheduled?.cancel()
    }

    func localChanged(_ model: Workspace) {
        conflict = false
        conflictSnapshot = nil
        schedule(model, delay: 4)
    }

    private func schedule(_ model: Workspace, delay: Int) {
        scheduled?.cancel()
        guard active, settings?.automatic == true, !conflict else { return }
        scheduled = Task { [weak self, weak model] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard let self, let model, active, !conflict else { return }
            run(model)
        }
    }

    private func restartTimer(_ model: Workspace) {
        periodic?.cancel()
        guard active, settings?.automatic == true else { return }
        periodic = Task { [weak self, weak model] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(300)) } catch { return }
                guard let self, let model, active else { return }
                if !conflict { run(model) }
            }
        }
    }

    func configure(_ value: CloudSettings, model: Workspace) {
        guard !busy else { return }
        var next = value
        if next.service.record.isEmpty, next.service.provider != .gist { next.service.record = "netcatty-vault.json" }
        if let current = settings, current.sameTarget(next) {
            next.device = current.device
            next.lastSuccess = current.lastSuccess
            next.version = current.version
        } else {
            next.device = UUID()
            next.lastSuccess = nil
            next.version = nil
        }
        do {
            try Vault.save(next, as: account)
            settings = next
            conflict = false
            conflictSnapshot = nil
            restartTimer(model)
            run(model)
        } catch { show(error) }
    }

    func turnOff() {
        guard !busy, var config = settings else { return }
        config.automatic = false
        do {
            try Vault.save(config, as: account)
            settings = config
            scheduled?.cancel()
            periodic?.cancel()
            message = "已暂停自动同步，保留同步历史。"
            failure = false
        } catch { show(error) }
    }

    func disconnect(_ model: Workspace) {
        guard !busy else { return }
        do {
            try Vault.forgetSync()
            scheduled?.cancel()
            periodic?.cancel()
            settings = nil
            conflict = false
            conflictSnapshot = nil
            failure = false
            message = "已清除本机同步配置，未删除主机资料或云端文件。"
            var shelf = model.shelf
            shelf.syncAccount = nil
            shelf.syncCheckpoint = nil
            try model.commit(shelf, synchronized: true)
        } catch { show(error) }
    }

    private func show(_ error: Error) {
        failure = true
        message = error.localizedDescription
    }

    func run(_ model: Workspace, resolution: SyncPlan.Resolution = .ask) {
        guard !busy, var config = settings, model.loaded else { return }
        let local = model.shelf, revision = model.revision
        let base = local.syncAccount == config.device ? local.syncCheckpoint : nil
        busy = true
        message = "正在检查云端版本…"
        failure = false
        Task {
            defer { busy = false }
            do {
                let prior = try await config.service.readVersion()
                if resolution != .ask {
                    guard let snapshot = conflictSnapshot, snapshot.0 == prior.data, snapshot.1 == revision else {
                        conflict = false
                        conflictSnapshot = nil
                        throw SyncFailure.changed
                    }
                }
                let plan: SyncPlan
                let secret = config.password, device = config.device.uuidString
                let downloaded = prior.data
                do {
                    plan = try await Task.detached(priority: .utility) {
                        try SyncPlan.prepare(local: local, baseline: base, remote: downloaded,
                                             password: secret, device: device, resolve: resolution)
                    }.value
                } catch let error as SyncFailure {
                    if case .conflict = error {
                        conflict = true
                        conflictSnapshot = (prior.data, revision)
                    }
                    throw error
                }
                guard model.revision == revision else { throw SyncFailure.changed }
                if let data = plan.upload {
                    message = "正在上传并回读校验…"
                    let record = try await config.service.writeVersion(data, replacing: prior)
                    if config.service.record != record {
                        config.service.record = record
                        try Vault.save(config, as: account)
                        settings = config
                    }
                }
                guard model.revision == revision else { throw SyncFailure.changed }
                if base != plan.checkpoint || plan.changed {
                    var merged = plan.shelf
                    merged.syncAccount = config.device
                    merged.syncCheckpoint = plan.checkpoint
                    try model.commit(merged, synchronized: true)
                }
                config.lastSuccess = Date()
                config.version = plan.version
                try Vault.save(config, as: account)
                settings = config
                conflict = false
                conflictSnapshot = nil
                message = (plan.upload != nil ? "已合并并校验云端数据" : plan.changed ? "已从云端更新" : "两端已一致")
                    + " · " + plan.shelf.summary
            } catch SyncFailure.changed {
                show(SyncFailure.changed)
                schedule(model, delay: 2)
            } catch { show(error) }
        }
    }
}

struct CloudView: View {
    @Environment(Workspace.self) private var model
    @State private var draft = CloudSettings()
    @State private var confirmation = ""
    @State private var confirmSave = false
    @State private var resolve = false
    @State private var disconnect = false
    @State private var loaded = false

    private var sync: CloudCoordinator { model.cloud }
    private var provider: RemoteBackup.Provider { draft.service.provider }
    private var ready: Bool {
        !draft.password.isEmpty && draft.password == confirmation && !draft.service.secret.isEmpty &&
            (provider == .gist || (!draft.service.endpoint.isEmpty && !draft.service.username.isEmpty))
    }

    var body: some View {
        Form {
            Section {
                if let current = sync.settings {
                    LabeledContent("服务", value: current.service.provider.rawValue)
                    if !current.service.record.isEmpty {
                        LabeledContent("同步文件") { Text(current.service.record).textSelection(.enabled) }
                    }
                    if let date = current.lastSuccess {
                        LabeledContent("上次成功", value: date.formatted(date: .abbreviated, time: .standard))
                    }
                    if let version = current.version { LabeledContent("云端版本", value: String(version)) }
                    if current.automatic {
                        Button("暂停自动同步") { sync.turnOff(); draft.automatic = false }
                    }
                    if sync.conflict {
                        Button("处理冲突") { resolve = true }
                    }
                    Button("立即同步") { sync.run(model) }
                }
                if sync.busy { ProgressView() }
                if !sync.message.isEmpty {
                    Text(sync.message).font(.footnote).foregroundStyle(sync.failure ? Color.red : Color.secondary)
                }
            } header: { Text("双向同步") } footer: {
                Text("同步主机、身份与登录凭据、密钥、代理、分组、片段、脚本和笔记。不上传 AI 密钥、聊天记录或已信任指纹。首次同步前建议先导出一份加密备份。")
            }
            Section {
                Picker("存储服务", selection: $draft.service.provider) {
                    ForEach(RemoteBackup.Provider.allCases, id: \.self) { service in
                        Text(service.rawValue).tag(service)
                    }
                }.onChange(of: provider) { _, value in
                    if sync.settings?.service.provider == value, let original = sync.settings {
                        draft = original
                        confirmation = draft.password
                    } else {
                        draft = CloudSettings()
                        draft.service.provider = value
                        confirmation = ""
                    }
                }
                if provider != .gist {
                    TextField(provider == .s3 ? "HTTPS 存储桶地址（含目录）" : "HTTPS WebDAV 目录地址",
                        text: Binding(get: { draft.service.endpoint }, set: {
                            if $0 != draft.service.endpoint { draft.service.secret = "" }
                            draft.service.endpoint = $0
                        })).keyboardType(.URL)
                    if provider == .s3 { TextField("区域", text: $draft.service.region) }
                    TextField(provider == .s3 ? "Access Key ID" : "用户名", text: $draft.service.username)
                }
                SecureField(provider == .gist ? "GitHub Gist 令牌" : provider == .s3 ? "Secret Access Key" : "应用密码",
                            text: $draft.service.secret)
                if provider == .gist {
                    GistLogin(token: $draft.service.secret)
                    DesktopGists(service: $draft.service)
                }
                TextField(provider == .gist ? "私密 Gist ID，留空新建" : "netcatty-vault.json", text: $draft.service.record)
                SecureField("保险库主密码", text: $draft.password)
                SecureField("再次输入主密码", text: $confirmation)
                Toggle("自动同步", isOn: $draft.automatic).accessibilityIdentifier("cloud.automatic")
                Button("保存并同步") { confirmSave = true }.disabled(!ready)
            } header: { Text("同步配置") } footer: {
                Text("主密码和服务配置仅存放在本机钥匙串。开启后，启动、回到前台和本机修改 4 秒后会同步，前台每 5 分钟检查一次。未保存的配置不会用于同步。")
            }
            if sync.settings != nil {
                Section {
                    Button("断开云同步并清除凭据", role: .destructive) { disconnect = true }
                }
            }
        }
        .navigationTitle("云同步").navigationBarTitleDisplayMode(.inline)
        .autocorrectionDisabled().textInputAutocapitalization(.never)
        .disabled(sync.busy)
        .onAppear {
            if !loaded {
                draft = sync.settings ?? CloudSettings()
                confirmation = draft.password
                loaded = true
            }
        }
        .onChange(of: sync.settings?.service.record) { _, id in
            if let id, provider == sync.settings?.service.provider { draft.service.record = id }
        }
        .alert("断开云同步？", isPresented: $disconnect) {
            Button("断开", role: .destructive) {
                sync.disconnect(model)
                if sync.settings == nil {
                    draft = CloudSettings()
                    confirmation = ""
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将移除本机同步账户、主密码和同步基线。保险库、独立备份和云端文件保留。重新连接会建立新基线。")
        }
        .alert("确认双向同步？", isPresented: $confirmSave) {
            Button("保存并同步") { sync.configure(draft, model: model) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("请确认 \(provider.rawValue) 的账户和路径。同步会将包括登录凭据、笔记及保留的桌面记录的保险库加密后合并到云端，也会应用另一端的修改与删除。切换目标将重新建立同步基线。")
        }
        .confirmationDialog("仅处理有冲突的修改，其他变更照常合并", isPresented: $resolve, titleVisibility: .visible) {
            Button("冲突时保留本机修改") { sync.run(model, resolution: .local) }
            Button("冲突时保留云端修改") { sync.run(model, resolution: .remote) }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct DesktopGists: View {
    @Binding var service: RemoteBackup
    @State private var searching = false
    @State private var candidates = [String]()
    @State private var message: String?
    @State private var discovery: Task<Void, Never>?
    @State private var generation = UUID()
    var body: some View {
        Button {
            let current = service
            let token = UUID()
            generation = token
            message = nil
            candidates = []
            searching = true
            discovery = Task {
                do {
                    let ids = try await current.discoverGists()
                    guard !Task.isCancelled, generation == token, service.secret == current.secret else { return }
                    candidates = ids
                    message = ids.isEmpty ? "没有找到匹配的私密保险库，可手动填写 ID。" : "选择要同步的保险库，再点保存并同步。"
                } catch {
                    guard !Task.isCancelled, generation == token else { return }
                    message = error.localizedDescription
                }
                searching = false
            }
        } label: {
            HStack {
                Label("查找桌面版保险库", systemImage: "magnifyingglass")
                if searching { ProgressView() }
            }
        }.disabled(searching || service.secret.isEmpty)
        .onChange(of: service.secret) { reset() }
        .onDisappear { reset() }
        if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
        ForEach(candidates, id: \.self) { id in
            Button {
                service.record = id
            } label: {
                Label(id, systemImage: service.record == id ? "checkmark.circle.fill" : "lock.doc").font(.caption.monospaced())
            }
        }
    }
    private func reset() {
        discovery?.cancel()
        generation = UUID()
        candidates = []
        searching = false
        message = nil
    }
}
