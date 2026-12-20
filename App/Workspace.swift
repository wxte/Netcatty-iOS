import SwiftUI
import NetcattyCore

@Observable @MainActor
final class Conversation: Identifiable {
    let id = UUID()
    var history: [ChatMessage] = []
    var draft = ""
    var partial = ""
    var mode = CattyMode.suggest
    var steps: [CattyStep] = []
    var workflowTotal: Int?
    @ObservationIgnored var decision: CheckedContinuation<Bool, Never>?
    var excerpt: String?
    var problem: String?
}

@Observable @MainActor
final class Workspace {
    enum Tab: String, Hashable { case hosts, terminal, files, snippets, catty, settings }
    private var page = Tab.hosts
    var fullScreen = false
    var connectAfterChat = false
    var switcherPresented = false
    var quickInput = ""
    private var quickSessions = Set<UUID>()
    var chatPresented = false
    var chatTarget: UUID?
    var tab: Tab {
        get { page }
        set {
            if newValue == .catty {
                showChat(for: selection)
                return
            }
            guard newValue != page else { return }
            releaseKeyboard()
            fullScreen = false
            page = newValue
        }
    }
    func releaseKeyboard() {
        _ = UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
    func showChat(for id: UUID?) {
        releaseKeyboard()
        chooseChat(id)
        chatPresented = true
    }
    func dismissChat() { chatPresented = false }
    func showPending() {
        guard let pending else { return }
        showChat(for: sessions.first { chats[$0.id] === pending }?.id)
    }
    func chooseChat(_ sessionID: UUID?) {
        chatTarget = sessions.first { $0.id == sessionID }?.id
    }
    private(set) var shelf = Shelf()
    private(set) var revision = 0
    var profiles: [Profile] { shelf.profiles }
    var sessions: [Session] = []
    var events: [ConnectionEvent] = []
    private func track(_ session: Session) {
        let name = session.host.name
        session.onState = { [weak self] status in
            guard let self else { return }
            self.events.insert(ConnectionEvent(name: name, status: status), at: 0)
            if self.events.count > 100 { self.events.removeLast() }
        }
        session.onState?(session.state.rawValue)
    }
    var selection: UUID? {
        willSet {
            if newValue != selection, let current = active, current.terminal.isFirstResponder {
                _ = current.terminal.resignFirstResponder()
            }
        }
    }
    var active: Session? { sessions.first { $0.id == selection } }
    var online: Int { sessions.filter { $0.state == .online }.count }
    var problem: String?
    var loaded = false
    var ai = AISettings()
    let general = Conversation()
    private var chats: [UUID: Conversation] = [:]
    var chatSession: Session? { sessions.first { chats[$0.id] === chat } }
    @ObservationIgnored private var requestID = UUID()
    var chat: Conversation { (chatPresented ? chatTarget : selection).flatMap { chats[$0] } ?? general }
    private(set) var pending: Conversation?
    private(set) var phase = Reminders.Phase.connected
    let reminders = Reminders()
    let cloud = CloudCoordinator()
    @ObservationIgnored private var reply: Task<Void, Never>?
    @ObservationIgnored private var background = [UUID: UIBackgroundTaskIdentifier]()
    @ObservationIgnored private var pendingExcerpt: String?
    @ObservationIgnored private var deferredAlert = false

    init() {
        reminders.onOpen = { [weak self] url in self?.handle(url) }
    }

    private var previewMode = false
    func load() {
        guard !loaded else { return }
        do {
            do {
                shelf = try Vault.read("profiles") ?? Shelf()
            } catch is DecodingError {
                var firstVersion = Shelf()
                firstVersion.profiles = try Vault.read("profiles") ?? []
                shelf = firstVersion
            }
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-NetcattyLayoutFixture") {
                previewMode = true
                var preview = Shelf()
                preview.groups = ["生产环境/亚洲", "生产环境/欧洲", "开发环境", "家用设备"]
                for (i, label) in ["上海节点", "伦敦节点", "测试 · Alpine", "存储与备份", "本地开发环境", "用于检查超长名称的数据库主机"].enumerated() {
                    var p = Profile()
                    p.host.label = label
                    p.host.user = "demo"
                    p.host.address = "node-\(i).example.invalid"
                    p.group = i < 2 ? preview.groups[i] : ""
                    p.tags = i == 2 ? ["测试", "Alpine"] : []
                    p.pinned = i == 2
                    preview.profiles.append(p)
                }
                shelf = preview
                if ProcessInfo.processInfo.arguments.contains("-NetcattyAnswerFixture") {
                    let steps: [CattyStep] = CattyWorkflow.Template.health.panels.map { panel in
                        var step = CattyStep(.inspect(panel), confirming: false)
                        step.state = .done
                        step.preview = "模拟数据"
                        return step
                    }
                    general.history = [
                        ChatMessage(.user, "检查下服务器"),
                        ChatMessage(.assistant, "### 巡检报告（模拟数据）\n- **负载** 近 1 分钟为 0.23，运行平稳。\n- **磁盘** 根目录已使用 46%，剩余 54%。\n- **进程与服务** 未发现异常。", steps: steps)
                    ]
                }
                loaded = true
                return
            }
            #endif
            ai = try Vault.read("ai") ?? AISettings()
            if ai.providerID == nil { ai.providerID = UUID() }
            loaded = true
        } catch { problem = error.localizedDescription }
    }

    func save(_ profile: Profile) throws {
        var next = shelf
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            next.profiles[index] = profile
        } else { next.profiles.insert(profile, at: 0) }
        if !profile.group.isEmpty && !next.groups.contains(profile.group) {
            next.groups.append(profile.group)
        }
        for entry in next.profiles where entry.host.jumpID != nil {
            _ = try next.gateways(entry.host)
        }
        try commit(next)
    }

    func commit(_ next: Shelf, synchronized: Bool = false) throws {
        guard loaded else { throw SyncFailure.changed }
        if !previewMode { try Vault.save(next, as: "profiles") }
        shelf = next
        revision += 1
        if !synchronized && !previewMode { cloud.localChanged(self) }
    }

    func change(_ edit: (inout Shelf) -> Void) {
        var next = shelf
        edit(&next)
        do { try commit(next) } catch { problem = error.localizedDescription }
    }

    func delete(_ profile: Profile) {
        if profiles.contains(where: { $0.host.jumpIDs.contains(profile.id) }) {
            problem = "该主机仍用作跳板，请先修改关联的主机。"
            return
        }
        do {
            var next = shelf
            next.profiles.removeAll { $0.id == profile.id }
            let id = profile.sourceID ?? profile.id.uuidString
            for index in next.notes.indices where next.notes[index].linkedHostIds.contains(id) {
                next.notes[index].linkedHostIds.removeAll { $0 == id }
                next.notes[index].updatedAt = Int64(Date().timeIntervalSince1970 * 1000)
            }
            try commit(next)
            for session in sessions.filter({ $0.host.id == profile.id }) { close(session) }
        } catch { problem = error.localizedDescription }
    }

    func quickConnect(_ destination: QuickConnect, user: String, fontSize: Double) {
        var host = NetcattyCore.Host()
        host.transport = destination.transport
        host.address = destination.hostname
        host.port = destination.port ?? (destination.transport == .ssh ? 22 : 23)
        host.user = destination.transport == .ssh ? user : ""
        guard host.isValid else { problem = "请检查连接地址、端口和用户名。"; return }
        let session = Session(host, fontSize: fontSize)
        quickSessions.insert(session.id)
        sessions.append(session)
        chats[session.id] = Conversation()
        selection = session.id
        tab = .terminal
        session.start(Credential())
        track(session)
    }

    func open(_ profile: Profile, fontSize: Double) {
        let resolved: Profile
        let jump: [Profile]
        do {
            resolved = try shelf.resolved(profile)
            jump = try shelf.gateways(profile.host)
        } catch { problem = error.localizedDescription; return }
        let session = Session(profile.host, fontSize: fontSize)
        sessions.append(session)
        chats[session.id] = Conversation()
        selection = session.id
        tab = .terminal
        session.start(resolved.credential, via: jump)
        track(session)
    }

    func retry(_ session: Session, trust: String? = nil) {
        if quickSessions.contains(session.id) {
            session.start(Credential(), accept: trust)
            return
        }
        guard let profile = profiles.first(where: { $0.host == session.host }) else {
            session.oneTimeSecret = nil
            problem = "主机资料已修改，请从主机列表重新连接。"
            return
        }
        do {
            let resolved = try shelf.resolved(profile)
            let jump = try shelf.gateways(profile.host)
            session.start(resolved.credential, accept: trust, via: jump)
        } catch {
            session.oneTimeSecret = nil
            problem = error.localizedDescription
        }
    }

    func close(_ session: Session) {
        guard let index = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        if let chat = chats.removeValue(forKey: session.id), pending === chat { cancel() }
        if chatTarget == session.id {
            if chatPresented { dismissChat() }
            chatTarget = nil
        }
        quickSessions.remove(session.id)
        session.dispose()
        sessions.removeAll { $0.id == session.id }
        if selection == session.id {
            selection = sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)].id
        }
        if sessions.isEmpty { fullScreen = false }
    }

    func foreground() {
        load()
        if loaded && !previewMode { cloud.foreground(self) }
        deferredAlert = false
        reminders.clear()
        if pending == nil { phase = .connected; reminders.preview = nil }
        refresh()
    }

    func enterBackground() {
        cloud.pause()
        if deferredAlert || phase == .approval {
            deferredAlert = false
            reminders.refresh(connections: online, phase: phase, alert: true)
        }
    }

    func handle(_ url: URL) {
        guard url.scheme == "netcatty-ios", let section = url.host, ["terminal", "catty"].contains(section) else { return }
        if section == "catty" && url.lastPathComponent == "general" { showChat(for: nil); return }
        guard let id = UUID(uuidString: url.lastPathComponent), sessions.contains(where: { $0.id == id }) else {
            if section == "catty" { problem = "对应会话已结束，已存档的回答可在 Catty 的本机记录中查看。" }
            return
        }
        if section == "catty" { showChat(for: id) }
        else {
            dismissChat()
            selection = id
            tab = .terminal
        }
    }

    func refresh() {
        if phase == .approval, let pending,
           !sessions.contains(where: { chats[$0.id] === pending && $0.state == .online && $0.connection != nil }) {
            cancel()
            pending.problem = CattyRunError.disconnected.localizedDescription
            return
        }
        if phase == .connected { selectLiveTarget() }
        reminders.refresh(connections: online, phase: phase)
    }

    private func selectLiveTarget() {
            let target = active?.state == .online ? active : sessions.first { $0.state == .online }
            reminders.sessionID = target?.id
            reminders.hostName = target.map { String($0.host.name.prefix(40)) }
            reminders.preview = nil
    }

    var savedProviders: [AISettings] {
        (ai.model.isEmpty ? [] : [ai.standalone]) + (ai.otherProviders ?? [])
    }

    func removeProvider(_ item: AISettings) throws {
        guard item.providerID != ai.providerID else { return }
        var next = ai
        next.otherProviders?.removeAll { $0.providerID == item.providerID }
        try Vault.save(next, as: "ai")
        ai = next
    }

    func configure(_ value: AISettings) throws {
        var settings = value.standalone
        if settings.providerID == nil { settings.providerID = UUID() }
        settings.otherProviders = savedProviders.filter { $0.providerID != settings.providerID }
        _ = try CattyClient.url(settings.endpoint)
        guard !settings.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              settings.model.utf8.count <= 512, settings.model.rangeOfCharacter(from: .controlCharacters) == nil,
              settings.key.rangeOfCharacter(from: .controlCharacters) == nil else { throw CattyError.configuration }
        try Vault.save(settings, as: "ai")
        if settings.providerID != ai.providerID || settings.endpoint != ai.endpoint || settings.key != ai.key {
            cancel()
            for chat in [general] + Array(chats.values) {
                chat.history = []
                chat.mode = .suggest
                chat.steps = []
                chat.partial = ""
                chat.draft = ""
                chat.excerpt = nil
                chat.problem = nil
            }
        }
        ai = settings
    }

    func decide(_ step: CattyStep, chat: Conversation, allow: Bool) {
        guard self.chat === chat, pending === chat, chat.steps.last?.id == step.id,
              let continuation = chat.decision else { return }
        chat.decision = nil
        continuation.resume(returning: allow)
    }

    private func runTool(_ op: CattyOperation, chat: Conversation, token: UUID, mode: CattyMode,
                         session: Session, link: Connection, timeout: Int, label: String? = nil) async throws -> String? {
        func check() throws {
            try Task.checkCancellation()
            guard requestID == token, pending === chat, (label != nil || chats[session.id] === chat),
                  sessions.contains(where: { $0 === session }),
                  session.state == .online, session.connection === link else {
                throw CattyRunError.disconnected
            }
        }
        try check()
        guard mode != .suggest, !op.isChange || mode.permitsChanges else { return nil }
        let index = chat.steps.count
        let required = mode.requiresApproval(op)
        chat.steps.append(CattyStep(op, confirming: required, label: label))
        reminders.showStep(index + 1, operation: op)
        if !required { refresh() }
        if required {
            phase = .approval
            reminders.refresh(connections: online, phase: phase, alert: UIApplication.shared.applicationState == .background)
            let allowed = await withCheckedContinuation { chat.decision = $0 }
            try check()
            deferredAlert = false
            phase = .working
            refresh()
            if !allowed {
                chat.steps[index].state = .declined
                return nil
            }
            chat.steps[index].state = .running
        }
        do {
            let value = try await link.performCatty(op, timeout: timeout)
            try check()
            chat.steps[index].preview = CattyPrivacy.redact(String(value.prefix(6000)),
                identities: [session.host.address, session.host.label])
            chat.steps[index].state = value.hasPrefix("退出码：") && !value.hasPrefix("退出码：0\n") ? .failed : .done
            reminders.detail = "已执行 \(index + 1) 步 · 分析中"
            refresh()
            return value
        } catch {
            try check()
            chat.steps[index].state = .failed
            if !op.isChange {
                let message = (error as? CattyError) == .timeout ? "本步等待超时，已停止读取。请换一种方法。" : "读取失败，系统工具可能不可用，不能据此判断状态。"
                chat.steps[index].preview = message
                return message
            }
            throw CattyRunError.operation
        }
    }

    func ask(_ chat: Conversation, workflow: CattyWorkflow? = nil, targets: [Session] = [], taskPrompt: String? = nil) {
        let question = (taskPrompt ?? chat.draft).trimmingCharacters(in: .whitespacesAndNewlines)
        let sources = targets.compactMap { item -> (Session, Connection)? in
            guard sessions.contains(where: { $0 === item }), item.state == .online,
                  let link = item.connection else { return nil }
            return (item, link)
        }
        if let workflow, workflow.targetCount != sources.count || chat.excerpt != nil {
            chat.problem = "目标会话已变化，或仍附有终端快照。请先核对。"
            return
        }
        guard self.chat === chat, !question.isEmpty, pending == nil, !ai.model.isEmpty else { return }
        let token = UUID()
        let defaults = UserDefaults.standard
        let limit = min(30, max(2, defaults.object(forKey: "catty.maxIterations") as? Int ?? 12))
        let timeout = min(120, max(5, defaults.object(forKey: "catty.timeout") as? Int ?? 30))
        chat.workflowTotal = workflow?.steps.count
        requestID = token
        chat.partial = ""
        let settings = ai, history = chat.history, excerpt = chat.excerpt
        let session = chatSession
        let link = session?.connection
        let mode: CattyMode = session?.state == .online && link != nil ? chat.mode : .suggest
        let identities = (session.map { [$0.host.address, $0.host.label] } ?? []) +
            targets.flatMap { [$0.host.address, $0.host.label] }
        reminders.detail = nil
        chat.steps = []
        deferredAlert = false
        pendingExcerpt = excerpt
        chat.problem = nil
        chat.draft = ""
        chat.excerpt = nil
        chat.history.append(ChatMessage(.user, question))
        pending = chat
        reminders.sessionID = chatSession?.id
        reminders.hostName = chatSession.map { String($0.host.name.prefix(40)) }
        reminders.preview = nil
        phase = .working
        refresh()
        background[token] = UIApplication.shared.beginBackgroundTask(withName: "Catty") { [weak self] in
            Task { @MainActor in
                self?.finishBackground(token)
                guard let self, self.requestID == token, self.pending === chat else { return }
                self.cancel(expired: true)
                chat.problem = "系统分配的后台时间已结束，请回到前台重试。"
            }
        }
        reply = Task {
            do {
                let progress: CattyClient.Progress = { [weak self, weak chat] partial in
                    guard let self, let chat, self.requestID == token,
                          self.pending === chat, !Task.isCancelled else { return }
                    chat.partial = partial
                }
                let answer: String
                if let workflow {
                    let sample = try await workflow.collect(identities: identities) { [weak self] step in
                        guard let self else { throw CancellationError() }
                        let (item, connection) = sources[step.target]
                        let label = step.label + " · " + item.host.name
                        let index = chat.steps.count
                        do {
                            return try await self.runTool(.inspect(step.panel), chat: chat, token: token, mode: .readOnly,
                                session: item, link: connection, timeout: timeout, label: label)
                        } catch CattyRunError.disconnected {
                            try Task.checkCancellation()
                            guard self.requestID == token, self.pending === chat else { throw CancellationError() }
                            if chat.steps.count == index {
                                chat.steps.append(CattyStep(.inspect(step.panel), confirming: false, label: label))
                            }
                            chat.steps[index].state = .failed
                            chat.steps[index].preview = "已断开或重新连接，跳过该项。"
                            return nil
                        }
                    }
                    try Task.checkCancellation()
                    guard requestID == token, pending === chat else { return }
                    reminders.detail = "正在汇总 \(chat.steps.count) 项检查"
                    refresh()
                    answer = try await CattyClient().reply(to: CattyPrivacy.redact(question, identities: identities),
                        endpoint: settings.endpoint, model: settings.model, apiKey: settings.key,
                        sharedExcerpt: sample, reasoningEffort: settings.reasoningEffort,
                        progress: settings.streaming == false ? nil : progress, inspection: true)
                } else {
                    answer = try await CattyClient().assist(to: question, history: history,
                    endpoint: settings.endpoint, model: settings.model, apiKey: settings.key, excerpt: excerpt,
                    effort: settings.reasoningEffort, mode: mode, identities: identities,
                    progress: settings.streaming == false ? nil : progress, maxIterations: limit) { [weak self] operation in
                        guard let self, let session, let link else { throw CattyRunError.disconnected }
                        return try await self.runTool(operation, chat: chat, token: token, mode: mode,
                                                      session: session, link: link, timeout: timeout)
                    }
                }
                guard !Task.isCancelled, requestID == token, pending === chat else { return }
                chat.partial = ""
                chat.history.append(ChatMessage(.assistant, answer, steps: chat.steps.isEmpty ? nil : chat.steps))
                chat.steps = []
                if chat.history.count > 60 { chat.history.removeFirst(chat.history.count - 60) }
                if UserDefaults.standard.bool(forKey: "catty.autoSave") {
                    do { try SavedChat.save(chat, automatic: true) }
                    catch { chat.problem = "本机自动存档未完成，请手动保存。" }
                }
                if UserDefaults.standard.bool(forKey: "island.preview") {
                    reminders.preview = String(CattyPrivacy.redact(answer, identities: identities).prefix(120))
                        .split(whereSeparator: \.isWhitespace).joined(separator: " ")
                }
                phase = .finished
            } catch {
                guard !Task.isCancelled, requestID == token, pending === chat else { return }
                recoverQuestion(chat)
                chat.problem = error.localizedDescription
                phase = .failed
            }
            pending = nil
            pendingExcerpt = nil
            reply = nil
            let state = UIApplication.shared.applicationState
            let inBackground = state == .background
            deferredAlert = state == .inactive
            if state == .active { phase = .connected; selectLiveTarget() }
            reminders.refresh(connections: online, phase: phase, alert: inBackground) {
                self.finishBackground(token)
            }
        }
    }

    private func recoverQuestion(_ chat: Conversation) {
        chat.decision?.resume(returning: false)
        chat.decision = nil
        if let last = chat.steps.indices.last, [.running, .confirming].contains(chat.steps[last].state) {
            chat.steps[last].state = .stopped
        }
        chat.partial = ""
        chat.excerpt = pendingExcerpt
        pendingExcerpt = nil
        if !chat.steps.isEmpty {
            chat.history.append(ChatMessage(.assistant, "本次请求已中止，请核对已执行的步骤。", steps: chat.steps))
            chat.steps = []
            return
        }
        if chat.history.last?.role == .user {
            let question = chat.history.removeLast().content
            if chat.draft.isEmpty { chat.draft = question }
        }
    }

    private func finishBackground(_ token: UUID) {
        if let id = background.removeValue(forKey: token), id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    func cancel(expired: Bool = false) {
        guard let pending else { return }
        finishBackground(requestID)
        requestID = UUID()
        reply?.cancel()
        reply = nil
        recoverQuestion(pending)
        self.pending = nil
        let shouldAlert = expired && UIApplication.shared.applicationState == .background
        phase = shouldAlert ? .failed : .connected
        if shouldAlert { reminders.refresh(connections: online, phase: phase, alert: true) }
        else { refresh() }
    }
}
