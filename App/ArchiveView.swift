import SwiftUI
import NetcattyCore
import UniformTypeIdentifiers

struct SettingsExtras: View {
    @AppStorage("appearance") private var appearance = "system"
    @AppStorage("hostLayout") private var layout = "grid"
    var body: some View {
        Section("外观与操作") {
            Picker("外观", selection: $appearance) {
                Text("跟随系统").tag("system")
                Text("浅色").tag("light")
                Text("深色").tag("dark")
            }
            Picker("保险库视图", selection: $layout) {
                Text("网格").tag("grid")
                Text("列表").tag("list")
                Text("分组树").tag("tree")
            }
            NavigationLink("背景图片") { BackgroundSettings() }
            NavigationLink("终端主题与快捷键") { TerminalPreferences() }
        }
    }
}

struct TransferSettings: View {
    var body: some View {
        Section("数据与连接") {
            NavigationLink("云同步") { CloudView() }.accessibilityIdentifier("cloud.settings")
            NavigationLink("导入旧版与加密备份") { ArchiveView() }
            NavigationLink("SSH 密钥") { KeyRingView() }
            NavigationLink("代理配置") { ProxyManager() }
            NavigationLink("管理分组") { GroupManager() }
        }
        Section { UpdateButton() }
    }
}

private struct UpdateButton: View {
    @State private var busy = false
    @State private var status = ""
    @AppStorage("checkForUpdates") private var automatic = true
    @AppStorage("lastVersionCheck") private var checked = 0.0
    @AppStorage("latestRelease") private var latest = ""
    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "" }
    private var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "" }

    private func check() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let url = URL(string: "https://api.github.com/repos/wxte/Netcatty-iOS/releases?per_page=5")!
            let (data, response) = try await URLSession.shared.data(from: url)
            struct Release: Decodable { let tag_name: String }
            guard (response as? HTTPURLResponse)?.statusCode == 200,
                  let first = try JSONDecoder().decode([Release].self, from: data).first else {
                throw URLError(.cannotParseResponse)
            }
            latest = first.tag_name
            checked = Date().timeIntervalSince1970
            status = ""
        } catch { if !Task.isCancelled { status = "暂时无法查询" } }
    }

    private var label: String {
        if !status.isEmpty { return status }
        if latest.isEmpty { return "版本记录" }
        return latest == "v" + version + "-alpha." + build ? "已是最新版本" : "最新 " + latest
    }

    var body: some View {
        Toggle("自动检查更新", isOn: $automatic)
            .task(id: automatic) {
                if automatic && Date().timeIntervalSince1970 - checked > 86400 { await check() }
            }
        LabeledContent("当前版本", value: version + " (" + build + ")")
        HStack {
            Button("检查更新") { Task { await check() } }.buttonStyle(.borderless).disabled(busy)
            Spacer()
            if busy { ProgressView() }
            else {
                Link(label,
                     destination: URL(string: "https://github.com/wxte/Netcatty-iOS/releases")!)
                    .font(.caption)
            }
        }
    }
}

private struct BackupDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    let data: Data
    init(_ data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws {
        guard let content = configuration.file.regularFileContents else { throw ArchiveError.invalid }
        data = content
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct ArchiveView: View {
    @Environment(Workspace.self) private var model
    @State private var importing = false
    @State private var exporting = false
    @State private var document: BackupDocument?
    @State private var password = ""
    @State private var confirm = ""
    @State private var summary: String?
    @State private var pending: ImportResult?
    @State private var revision = 0
    @State private var busy = false
    @State private var confirmUpload = false
    @State private var cloud = RemoteBackup()
    @State private var service = RemoteBackup.Provider.webdav

    private var canBackup: Bool { !password.isEmpty && password == confirm && model.shelf.total > 0 }

    var body: some View {
        Form {
            Section {
                Text(model.shelf.summary).font(.subheadline)
                SecureField("备份密码（明文导入留空）", text: $password)
                SecureField("导出时再次输入密码", text: $confirm)
            } header: { Text("本机保险库") } footer: {
                Text("导出包含主机登录凭据、密钥、代理、分组与片段，不含已信任指纹、AI 密钥或聊天内容。请妥善保存备份密码。")
            }
            Section {
                Button("导入 Netcatty JSON", systemImage: "square.and.arrow.down") { importing = true }
                Button("导出加密备份", systemImage: "square.and.arrow.up") { backup(toCloud: false) }.disabled(!canBackup)
                if let snapshot = model.shelf.syncCheckpoint {
                    Button("导出上次同步的完整加密文件", systemImage: "externaldrive") {
                        document = BackupDocument(snapshot)
                        exporting = true
                    }
                }
            } header: { Text("本地文件") } footer: {
                Text("可选择旧版导出的 netcatty-mobile-export.json，或先输入主密码再选择加密保险库。导入只补充新记录，确认前不会保存。完整同步文件使用原同步密码，保留桌面字段和同步历史，不含尚未同步的本机修改。")
            }
            cloudOptions
            if busy {
                Section { ProgressView("正在处理保险库…") }
            }
        }
        .disabled(busy)
        .navigationTitle("导入与备份").navigationBarTitleDisplayMode(.inline)
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .onAppear { loadConfig(service) }
        .onChange(of: service) { _, provider in loadConfig(provider) }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json, .plainText, .data]) { result in
            if case .success(let url) = result { load(url) }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .json,
                      defaultFilename: "netcatty-ios-backup") { result in
            document = nil
            switch result {
            case .success: summary = "加密备份已保存。"
            case .failure(let error): summary = error.localizedDescription
            }
        }
        .alert("保险库", isPresented: showing($summary)) { Button("好", role: .cancel) {} }
            message: { Text(summary ?? "") }
        .alert("确认导入？", isPresented: showing($pending), presenting: pending) { plan in
            Button("添加 \(plan.added) 条") {
                guard revision == model.revision else { summary = "本机数据已更改，请重新选择文件。"; return }
                do {
                    try model.commit(plan.shelf)
                    summary = "导入成功。\n" + plan.shelf.summary
                } catch { summary = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        } message: { plan in
            Text("合并后共有 \(plan.shelf.summary)。跳过 \(plan.skipped) 条重复、无效或暂不支持的记录。现有记录和会话保留。请在连接前核对地址和凭据。")
        }
        .alert("上传一份独立的加密备份？", isPresented: $confirmUpload) {
            Button("创建备份") { backup(toCloud: true) }
            Button("取消", role: .cancel) {}
        } message: {
            Text("上传到 \(service.rawValue)，每次创建新备份，保留现有文件。请确认服务地址和账户无误。")
        }
    }

    private var cloudOptions: some View {
        Section {
            Picker("服务", selection: $service) {
                ForEach(RemoteBackup.Provider.allCases, id: \.self) { p in Text(p.rawValue).tag(p) }
            }
            if service != .gist {
                TextField(service == .s3 ? "HTTPS 存储桶地址（含目录）" : "HTTPS WebDAV 目录地址",
                          text: Binding(get: { cloud.endpoint }, set: {
                    if cloud.endpoint != $0 { cloud.secret = "" }
                    cloud.endpoint = $0
                })).keyboardType(.URL)
                if service == .s3 { TextField("区域", text: $cloud.region) }
                TextField(service == .s3 ? "Access Key ID" : "用户名", text: $cloud.username)
            }
            SecureField(service == .gist ? "GitHub Gist 令牌" : service == .s3 ? "Secret Access Key" : "应用密码",
                        text: $cloud.secret)
            TextField(service == .gist ? "私密 Gist ID" : "要读取的文件名", text: $cloud.record)
            Button("保存服务配置") { saveConfig() }
            Button("从云端导入") { load(nil) }.disabled(cloud.record.isEmpty)
            Button("创建加密云备份") { confirmUpload = true }.disabled(!canBackup)
            if !cloud.record.isEmpty {
                Button("复制备份标识") { UIPasteboard.general.string = cloud.record }
            }
        } header: { Text("云端备份与恢复") } footer: {
            Text("凭据保存在钥匙串。仅手动创建独立备份，回读校验成功后保存标识。读取旧云端文件可输入 netcatty-vault.json 或 Gist ID。不会覆盖桌面同步文件。")
        }
    }

    private func loadConfig(_ provider: RemoteBackup.Provider) {
        cloud = (try? Vault.read("backup." + provider.rawValue)) ?? RemoteBackup()
        cloud.provider = provider
    }

    private func saveConfig() {
        do {
            try Vault.save(cloud, as: "backup." + service.rawValue)
            summary = "服务配置保存在本机钥匙串。"
        } catch { summary = error.localizedDescription }
    }

    private func load(_ file: URL?) {
        let snapshot = model.shelf, pass = password, config = cloud
        revision = model.revision
        busy = true
        Task {
            defer { busy = false }
            do {
                let plan = try await Task.detached(priority: .userInitiated) {
                    let data: Data
                    if let file {
                        let scoped = file.startAccessingSecurityScopedResource()
                        defer { if scoped { file.stopAccessingSecurityScopedResource() } }
                        let handle = try FileHandle(forReadingFrom: file)
                        defer { try? handle.close() }
                        data = try handle.read(upToCount: 16_777_217) ?? Data()
                    } else { data = try await config.download() }
                    return try snapshot.importing(data, password: pass)
                }.value
                if plan.added > 0 || plan.shelf.groups != snapshot.groups { pending = plan }
                else { summary = "没有新增内容。跳过 \(plan.skipped) 条重复、无效或不支持的记录。" }
            } catch { summary = error.localizedDescription }
        }
    }

    private func backup(toCloud: Bool) {
        let snapshot = model.shelf, pass = password, config = cloud
        guard canBackup else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let data = try await Task.detached(priority: .userInitiated) { try snapshot.archive(password: pass) }.value
                if toCloud {
                    let id = try await config.upload(data)
                    cloud.record = id
                    try Vault.save(cloud, as: "backup." + service.rawValue)
                    summary = "上传和回读校验成功。\n" + id
                } else {
                    document = BackupDocument(data)
                    exporting = true
                }
            } catch { summary = error.localizedDescription }
        }
    }
}
