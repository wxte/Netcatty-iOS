import SwiftUI
import NetcattyCore
import UserNotifications

struct ChatScreen: View {
    @Environment(Workspace.self) private var model
    @State private var configuring = false
    @State private var clearing = false
    @State private var browsing = false

    var body: some View {
        NavigationStack {
            ChatBody(chat: model.chat, configure: { configuring = true }).id(model.chat.id)
                .navigationTitle("Catty")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { SessionPicker() }
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Menu {
                            Button("模型设置", systemImage: "slider.horizontal.3") { configuring = true }
                            Button("存到本机", systemImage: "tray.and.arrow.down") {
                                do { try SavedChat.save(model.chat); browsing = true }
                                catch { model.chat.problem = error.localizedDescription }
                            }.disabled(model.pending === model.chat || model.chat.history.isEmpty)
                            Button("本机记录", systemImage: "clock") { browsing = true }
                            Button("清空对话", systemImage: "trash", role: .destructive) { clearing = true }
                                .disabled(model.pending === model.chat)
                        } label: { Image(systemName: "ellipsis.circle") }
                        Button("完成") { model.dismissChat() }
                    }
                }
                .alert("清除当前会话的对话？", isPresented: $clearing) {
                    Button("清空", role: .destructive) {
                        model.chat.history = []
                        model.chat.excerpt = nil
                        model.chat.problem = nil
                    }
                    Button("取消", role: .cancel) {}
                }
                .sheet(isPresented: $browsing) { SavedChatsView() }
                .sheet(isPresented: $configuring) {
                    NavigationStack { ModelEditor(settings: model.ai) }
                }
        }
    }
}

private struct ChatBody: View {
    @Environment(Workspace.self) private var model
    @Bindable var chat: Conversation
    let configure: () -> Void
    @FocusState private var typing: Bool
    @State private var sampling = false
    @State private var composing = false
    private var working: Bool { model.pending === chat }

    private func sample(_ panel: SystemPanel, session: Session) {
        guard let link = session.connection, !sampling, !working else { return }
        sampling = true
        Task {
            defer { sampling = false }
            do {
                let output = try await link.inspect(panel)
                guard model.chat === chat, model.chatSession === session, session.connection === link,
                      !working, chat.excerpt == nil else { return }
                chat.excerpt = String(output.prefix(8000))
                if chat.draft.isEmpty {
                    chat.draft = "请根据附带的\(panel.rawValue)数据，解释服务器的当前情况，并列出需要我确认的问题。"
                }
            } catch { chat.problem = "无法读取数据，请检查当前连接和系统工具。" }
        }
    }

    private func attachments(_ session: Session) -> some View {
        Menu {
            Button("终端选区或当前屏幕") {
                guard model.chat === chat, model.chatSession === session else { return }
                chat.excerpt = session.excerpt
            }
            if session.connection != nil {
                Section("通过 SSH 读取并预览，确认后再发送") {
                    ForEach(SystemPanel.allCases, id: \.self) { panel in
                        Button(panel.rawValue) { sample(panel, session: session) }
                    }
                }
            }
        } label: {
            if sampling { ProgressView() }
            else { Image(systemName: "terminal").font(.title3).frame(width: 34, height: 38) }
        }.accessibilityLabel("预览终端选区或服务器状态").disabled(working || sampling || chat.excerpt != nil)
    }

    private var ssh: Session? {
        guard let session = model.chatSession, session.state == .online, session.connection != nil else { return nil }
        return session
    }

    private var intro: String {
        guard ssh != nil else {
            return "这里可以直接提问。要检查服务器，请从左上角选择在线 SSH 会话，再开启自主排查。"
        }
        switch chat.mode {
        case .automatic:
            return "直接问“服务器为什么变慢了？”Catty 会在这台主机上逐步查询，根据结果选择下一步，最后汇总发现。"
        case .readOnly:
            return "直接描述现象，Catty 会自动读取这台主机上的相关信息并分析原因。"
        case .confirm:
            return "告诉 Catty 要检查什么。每一步都会先列出操作，等你确认后再继续。"
        case .suggest:
            return "当前只提供建议。开启自主排查后，问一次就能连续检查这台主机，不需要手动输入命令。"
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 12) {
            Image(systemName: "sparkles").font(.largeTitle).foregroundStyle(Color.clay)
            Text(ssh == nil ? "有什么想问的？" : "想检查什么？").font(.title2.bold())
            Text(intro).font(.subheadline).foregroundStyle(.secondary)
            if model.ai.model.isEmpty {
                Button("配置 Catty", action: configure).buttonStyle(.borderedProminent)
            } else if ssh != nil && chat.mode == .automatic {
                Button("开始排查服务器", systemImage: "play.fill") {
                    guard chat.draft.isEmpty, chat.excerpt == nil, model.pending == nil, ssh != nil else { return }
                    typing = false
                    model.ask(chat, taskPrompt: "检查下服务器")
                }.buttonStyle(.bordered).disabled(!chat.draft.isEmpty || chat.excerpt != nil || model.pending != nil)
            }
        }.padding(.vertical, 24)
    }

    private var messages: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if chat.history.isEmpty { welcome }
                    ForEach(chat.history) { message in
                        if message.role == .user {
                            Text(verbatim: message.content).textSelection(.enabled)
                                .padding(13).background(Color.clay.opacity(0.12), in: RoundedRectangle(cornerRadius: 18))
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        } else {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Catty", systemImage: "sparkles").font(.footnote.bold()).foregroundStyle(Color.clay)
                                if let steps = message.steps { CattySteps(steps: steps) }
                                CattyAnswer(answer: message.content, chat: chat)
                                Button("复制回答", systemImage: "doc.on.doc") {
                                    UIPasteboard.general.string = message.content
                                }.font(.caption).accessibilityIdentifier("catty.copyAnswer")
                            }
                        }
                    }
                    if working {
                        CattySteps(steps: chat.steps)
                        if !chat.partial.isEmpty { Text(verbatim: chat.partial).lineSpacing(4) }
                        if let session = model.chatSession, let step = chat.steps.last, step.state == .confirming {
                            CattyApproval(chat: chat, session: session, step: step)
                        }
                    }
                    if let issue = chat.problem { Text(issue).font(.footnote).foregroundStyle(.red) }
                    Color.clear.frame(height: 1).id("end")
                }.padding()
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: chat.steps.count) { reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat.steps.last?.state) { reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat.partial) { reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat.problem) { reader.scrollTo("end", anchor: .bottom) }
            .onChange(of: chat.history.last?.id, initial: true) {
                if !chat.history.isEmpty { reader.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    private var modelPicker: some View {
        Menu {
            ForEach(model.ai.models ?? [model.ai.model], id: \.self) { name in
                Button(name) {
                    var next = model.ai
                    next.model = name
                    do { try model.configure(next) } catch { chat.problem = error.localizedDescription }
                }
            }
            Button("管理模型", action: configure)
        } label: {
            HStack(spacing: 3) {
                Text(verbatim: model.ai.model).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }.frame(minHeight: 32)
        }.disabled(model.pending != nil)
    }

    private var sessionLabel: String {
        guard let session = model.chatSession else { return "独立对话" }
        if ssh != nil { return session.host.name + " · " + session.host.user + "@" + session.host.endpoint }
        return session.host.name + " · " + session.state.rawValue
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let ssh {
                    CattyAccess(chat: chat, session: ssh)
                } else {
                    Label(CattyMode.suggest.displayName, systemImage: "text.bubble").foregroundStyle(.secondary)
                        .accessibilityIdentifier("catty.mode")
                }
                Spacer(minLength: 0)
                Button { typing = false; composing = true } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("自选任务", systemImage: "checklist").fixedSize()
                        Image(systemName: "checklist")
                    }
                    .frame(minWidth: 40, minHeight: 44).contentShape(Rectangle())
                }
                .foregroundStyle(.secondary)
                .accessibilityLabel("自动任务，自选主机和检查项")
                .accessibilityIdentifier("catty.tasks")
                .disabled(model.pending != nil || chat.excerpt != nil)
            }.font(.footnote.weight(.medium))
            if model.chatSession != nil || !model.ai.model.isEmpty {
                HStack(spacing: 10) {
                    Text(verbatim: sessionLabel).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.secondary).accessibilityIdentifier("catty.target")
                    Spacer(minLength: 0)
                    if !model.ai.model.isEmpty { modelPicker }
                }.font(.caption)
            }
        }.padding(.horizontal, 16)
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 9) {
            if let session = model.chatSession { attachments(session) }
            TextField(ssh != nil && chat.mode == .automatic ? "描述要排查的问题" : "询问 Catty",
                      text: $chat.draft, axis: .vertical)
                .focused($typing).lineLimit(1...5).padding(.vertical, 9)
                .accessibilityIdentifier("catty.prompt")
            Button {
                typing = false
                if model.ai.model.isEmpty { configure() }
                else { model.ask(chat) }
            } label: {
                Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 44)
            }
            .accessibilityLabel("发送")
            .accessibilityIdentifier("catty.send")
            .disabled(sampling || model.pending != nil || chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .padding(.leading, 12).padding(.trailing, 5).padding(.vertical, 4)
        .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22))
        .padding(.horizontal, 12).padding(.bottom, 9)
    }

    private var progress: String {
        let n = chat.steps.count
        if !chat.partial.isEmpty { return "正在整理回答" }
        if let total = chat.workflowTotal {
            if n == total && chat.steps.last?.state != .running { return "正在汇总 \(n) 项检查" }
            return "自选任务 · \(n) / \(total) 步"
        }
        guard let last = chat.steps.last else {
            return ssh != nil && chat.mode == .automatic ? "正在分析问题，选择诊断步骤" : "正在分析问题"
        }
        switch last.state {
        case .confirming: return "第 \(n) 步 · 等待确认"
        case .running: return "第 \(n) 步 · 执行中"
        case .done: return "第 \(n) 步完成 · 正在分析结果"
        case .declined: return "已拒绝第 \(n) 步"
        case .failed: return "第 \(n) 步失败 · 正在分析原因"
        case .stopped: return "已停止"
        }
    }

    private var running: some View {
        HStack(spacing: 10) {
            if chat.steps.last?.state == .confirming {
                Image(systemName: "hand.raised.fill").foregroundStyle(Color.orange)
            } else { ProgressView().controlSize(.small) }
            VStack(alignment: .leading, spacing: 4) {
                Text(progress).font(.footnote.bold()).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("catty.progress")
                if chat.workflowTotal == nil {
                    Text(verbatim: (ssh == nil ? CattyMode.suggest : chat.mode).displayName + " · " + sessionLabel)
                        .lineLimit(2).truncationMode(.middle).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            Button {
                guard model.pending === chat else { return }
                model.cancel()
            } label: {
                ViewThatFits(in: .horizontal) {
                    Label("停止", systemImage: "stop.circle.fill").fixedSize()
                    Image(systemName: "stop.circle.fill").font(.title2)
                }
            }
            .buttonStyle(.bordered).tint(.red).layoutPriority(1).accessibilityLabel("停止")
            .accessibilityIdentifier("catty.stop")
        }.padding(.horizontal, 16).padding(.vertical, 12)
    }

    var body: some View {
        VStack(spacing: 0) {
            messages
            Divider()
            if working {
                running
            } else {
                if chat.excerpt != nil {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack {
                            Text("本次附带的终端内容，请先删去敏感信息").font(.caption)
                            Spacer()
                            Button("移除") { chat.excerpt = nil }.font(.caption)
                        }
                        TextEditor(text: Binding(get: { chat.excerpt ?? "" }, set: { chat.excerpt = String($0.prefix(8000)) }))
                            .frame(height: 104).font(.caption.monospaced())
                            .autocorrectionDisabled().textInputAutocapitalization(.never)
                    }.padding(.horizontal)
                }
                if let pending = model.pending, pending !== chat {
                    Button("查看进行中的任务", systemImage: "arrow.right.circle") { model.showPending() }
                        .font(.footnote).padding(.vertical, 5)
                }
                controls
                composer
            }
        }
        .onChange(of: working) { _, active in if active { typing = false } }
        .sheet(isPresented: $composing) { TaskComposer(chat: chat) }
    }
}

struct SettingsScreen: View {
    @Environment(Workspace.self) private var model
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("island") private var island = true
    @AppStorage("island.host") private var showName = false
    @AppStorage("island.preview") private var showPreview = false
    @AppStorage("reminders") private var reminders = false
    @AppStorage("catty.autoSave") private var autoSave = false
    @State private var permission = false

    var body: some View {
        Form {
            Section {
                Button("打开 Catty", systemImage: "sparkles") { model.tab = .catty }
            }
            SettingsExtras()
            TransferSettings()
            Section("终端") {
                Stepper("字号  \(Int(fontSize)) pt", value: $fontSize, in: 6...24)
                Text("长按空白处可粘贴。双击选词、三击选行，拖动手柄调整选区。")
                    .foregroundStyle(.secondary).font(.footnote)
            }
            Section {
                NavigationLink { ModelEditor(settings: model.ai) } label: {
                    LabeledContent("Catty 模型", value: model.ai.model.isEmpty ? "未配置" : model.ai.model)
                }
                NavigationLink("Catty 排查设置") { CattyLimits() }
                    .accessibilityIdentifier("catty.limits")
                Toggle("自动保存本机对话", isOn: $autoSave)
            } footer: { Text("兼容 Chat Completions。可在 SSH 对话中选择执行权限。聊天记录和密钥保存在本机，不加入云同步。") }
            Section {
                Toggle("灵动岛与锁屏实时活动", isOn: $island)
                if island {
                    Toggle("显示主机名称", isOn: $showName)
                    Toggle("显示 Catty 回答摘要", isOn: $showPreview)
                }
                Toggle("Catty 后台提醒", isOn: $reminders)
                    .onChange(of: reminders) { _, on in
                        if on {
                            Task {
                                let allowed = try? await UNUserNotificationCenter.current()
                                    .requestAuthorization(options: [.alert, .sound])
                                permission = allowed != true
                            }
                        } else { model.reminders.clear() }
                    }
                if permission && reminders {
                    Text("系统通知未授权，实时活动不可用时将无法提醒。").font(.footnote).foregroundStyle(.secondary)
                }
            } header: { Text("灵动岛") } footer: {
                Text("名称和摘要默认隐藏，开启后可能在锁屏显示敏感内容。后台回答完成或出错时优先使用实时活动，没有实时活动才发送系统通知。后台运行时长由 iOS 决定。")
            }
            Section {
                LabeledContent("Netcatty", value: (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") + " · 预览版")
                NavigationLink("开源许可") {
                    ScrollView {
                        Text(verbatim: acknowledgements).font(.caption).textSelection(.enabled).padding()
                    }.navigationTitle("开源许可")
                }
                Link("项目与反馈", destination: URL(string: "https://github.com/wxte/Netcatty-iOS")!)
            }
        }.toolbar(.hidden, for: .navigationBar)
    }

    private var acknowledgements: String {
        guard let url = Bundle.main.url(forResource: "Acknowledgements", withExtension: "txt"),
              let text = try? String(contentsOf: url, encoding: .utf8) else { return "GPL-3.0-or-later" }
        return text
    }
}

private struct ModelEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var settings: AISettings
    @State private var original: AISettings
    @State private var candidates = [String]()
    @State private var loading: Task<Void, Never>?
    @State private var generation = UUID()
    @State private var picking = false
    @State private var filter = ""

    init(settings: AISettings) {
        _settings = State(initialValue: settings)
        _original = State(initialValue: settings)
    }

    private func resetFetch() {
        generation = UUID()
        loading?.cancel()
        loading = nil
        candidates = []
        problem = nil
    }

    private func loadModels() {
        resetFetch()
        let token = generation, endpoint = settings.endpoint, key = settings.key
        loading = Task { @MainActor in
            defer { if generation == token { loading = nil } }
            do {
                let list = try await CattyClient().models(endpoint: endpoint, apiKey: key)
                guard !Task.isCancelled, generation == token, settings.endpoint == endpoint,
                      settings.key == key, original == model.ai else { return }
                candidates = list
                filter = ""
                picking = true
            } catch {
                if !Task.isCancelled && generation == token { problem = error.localizedDescription }
            }
        }
    }

    private var modelOptions: some View {
        Group {
            SecureField("API Key（按服务商要求）", text: Binding(get: { settings.key }, set: { value in
                if value != settings.key { resetFetch(); settings.key = value }
            }))
            if loading != nil {
                Button("取消拉取") { resetFetch() }
            } else {
                Button("拉取模型列表") { loadModels() }
            }
            if !candidates.isEmpty { Button("选择已拉取的模型（\(candidates.count)）") { picking = true } }
            Picker("思考强度", selection: $settings.reasoningEffort) {
                Text("默认（不发送）").tag(nil as CattyEffort?)
                ForEach(CattyEffort.allCases, id: \.rawValue) { effort in
                    Text(effort.rawValue).tag(Optional(effort))
                }
            }
        }
    }
    @State private var problem: String?

    var body: some View {
        Form {
            CattyProviders(draft: $settings, original: $original, reset: resetFetch)
            Section {
                TextField("HTTPS 接口，例如 https://example.com/v1", text: Binding(
                    get: { settings.endpoint },
                    set: { next in
                        if next != settings.endpoint {
                            resetFetch()
                            settings.key = ""; settings.models = []; settings.model = ""; settings.reasoningEffort = nil
                        }
                        settings.endpoint = next
                    }))
                    .keyboardType(.URL)
                TextField("模型 ID", text: $settings.model)
                Toggle("流式显示", isOn: Binding(get: { settings.streaming ?? true },
                    set: { settings.streaming = $0 }))
                if let names = settings.models {
                    ForEach(names, id: \.self) { name in
                        HStack {
                            Button(name) { settings.model = name }.buttonStyle(.borderless)
                            Spacer()
                            Button("移除", role: .destructive) {
                                settings.models?.removeAll { $0 == name }
                                if name == settings.model { settings.model = settings.models?.first ?? "" }
                            }.buttonStyle(.borderless)
                        }
                    }
                }
                modelOptions
            } header: { Text("OpenAI 兼容服务") } footer: {
                Text("请填写基础地址或完整的 /chat/completions 地址。修改地址后须重新输入密钥。修改服务地址或密钥会清空当前对话。保存不同模型 ID 可在对话中切换。")
            }
            if let problem { Text(problem).foregroundStyle(.red) }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
        .onDisappear { if !picking { resetFetch() } }
        .sheet(isPresented: $picking) {
            NavigationStack {
                List(candidates.filter { filter.isEmpty || $0.localizedCaseInsensitiveContains(filter) }, id: \.self) { name in
                    Button { settings.model = name; picking = false } label: { Text(verbatim: name) }
                }
                .searchable(text: $filter, prompt: "搜索模型 ID")
                .navigationTitle("选择模型").navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("取消") { picking = false } }
            }
        }
        .navigationTitle("Catty 模型").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    do {
                        guard original == model.ai else { problem = "服务配置已变更，请重新打开设置。"; return }
                        resetFetch()
                        settings.endpoint = settings.endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
                        settings.model = settings.model.trimmingCharacters(in: .whitespacesAndNewlines)
                        var names = settings.models ?? []
                        if !names.contains(settings.model) { names.insert(settings.model, at: 0) }
                        settings.models = names
                        try model.configure(settings)
                        dismiss()
                    } catch { problem = error.localizedDescription }
                }
            }
        }
    }
}
