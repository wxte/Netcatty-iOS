import SwiftUI
import NetcattyCore

@Observable @MainActor
final class Conversation: Identifiable {
    let id = UUID()
    var history: [ChatMessage] = []
    var draft = ""
    var partial = ""
    var excerpt: String?
    var problem: String?
}

@Observable @MainActor
final class Workspace {
    enum Tab: String, Hashable { case hosts, terminal, files, snippets, catty, settings }
    private var page = Tab.hosts
    var fullScreen = false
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
    func chooseChat(_ sessionID: UUID?) {
        chatTarget = sessions.first { $0.id == sessionID }?.id
    }
    private(set) var shelf = Shelf()
    private(set) var revision = 0
    var profiles: [Profile] { shelf.profiles }
    var sessions: [Session] = []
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
    @ObservationIgnored private var reply: Task<Void, Never>?
    @ObservationIgnored private var background = [UUID: UIBackgroundTaskIdentifier]()
    @ObservationIgnored private var pendingExcerpt: String?
    @ObservationIgnored private var deferredAlert = false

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
            ai = try Vault.read("ai") ?? AISettings()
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
            _ = try next.gateway(entry.host)
        }
        try commit(next)
    }

    func commit(_ next: Shelf) throws {
        try Vault.save(next, as: "profiles")
        shelf = next
        revision += 1
    }

    func change(_ edit: (inout Shelf) -> Void) {
        var next = shelf
        edit(&next)
        do { try commit(next) } catch { problem = error.localizedDescription }
    }

    func delete(_ profile: Profile) {
        if profiles.contains(where: { $0.host.jumpID == profile.id }) {
            problem = "该主机仍用作跳板，请先修改关联的主机。"
            return
        }
        do {
            var next = shelf
            next.profiles.removeAll { $0.id == profile.id }
            try commit(next)
            for session in sessions.filter({ $0.host.id == profile.id }) { close(session) }
        } catch { problem = error.localizedDescription }
    }

    func open(_ profile: Profile, fontSize: Double) {
        let resolved: Profile
        let jump: Profile?
        do {
            resolved = try shelf.resolved(profile)
            jump = try shelf.gateway(profile.host)
        } catch { problem = error.localizedDescription; return }
        let session = Session(profile.host, fontSize: fontSize)
        sessions.append(session)
        chats[session.id] = Conversation()
        selection = session.id
        tab = .terminal
        session.start(resolved.credential, via: jump)
    }

    func retry(_ session: Session, trust: String? = nil) {
        guard let profile = profiles.first(where: { $0.host == session.host }) else {
            session.oneTimeSecret = nil
            problem = "主机资料已修改，请从主机列表重新连接。"
            return
        }
        do {
            let resolved = try shelf.resolved(profile)
            let jump = try shelf.gateway(profile.host)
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
        session.dispose()
        sessions.removeAll { $0.id == session.id }
        if selection == session.id {
            selection = sessions.isEmpty ? nil : sessions[min(index, sessions.count - 1)].id
        }
        if sessions.isEmpty { fullScreen = false }
    }

    func foreground() {
        load()
        deferredAlert = false
        reminders.clear()
        if pending == nil { phase = .connected; reminders.preview = nil }
        refresh()
    }

    func enterBackground() {
        if deferredAlert {
            deferredAlert = false
            reminders.refresh(connections: online, phase: phase, alert: true)
        }
    }

    func handle(_ url: URL) {
        guard url.scheme == "netcatty-ios", let section = url.host, ["terminal", "catty"].contains(section) else { return }
        if section == "catty" && url.lastPathComponent == "general" { showChat(for: nil); return }
        guard let id = UUID(uuidString: url.lastPathComponent), sessions.contains(where: { $0.id == id }) else { return }
        if section == "catty" { showChat(for: id) }
        else {
            dismissChat()
            selection = id
            tab = .terminal
        }
    }

    func refresh() {
        if phase == .connected {
            let target = active?.state == .online ? active : sessions.first { $0.state == .online }
            reminders.sessionID = target?.id
            reminders.hostName = target.map { String($0.host.name.prefix(40)) }
            reminders.preview = nil
        }
        reminders.refresh(connections: online, phase: phase)
    }

    func configure(_ settings: AISettings) throws {
        _ = try CattyClient.url(settings.endpoint)
        guard !settings.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              settings.model.utf8.count <= 512, settings.model.rangeOfCharacter(from: .controlCharacters) == nil,
              settings.key.rangeOfCharacter(from: .controlCharacters) == nil else { throw CattyError.configuration }
        try Vault.save(settings, as: "ai")
        if settings.endpoint != ai.endpoint || settings.key != ai.key {
            cancel()
            for chat in [general] + Array(chats.values) {
                chat.history = []
                chat.partial = ""
                chat.draft = ""
                chat.excerpt = nil
                chat.problem = nil
            }
        }
        ai = settings
    }

    func ask(_ chat: Conversation) {
        let question = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard self.chat === chat, !question.isEmpty, pending == nil, !ai.model.isEmpty else { return }
        let token = UUID()
        requestID = token
        chat.partial = ""
        let settings = ai, history = chat.history, excerpt = chat.excerpt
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
                let answer = try await CattyClient().reply(to: question, history: history,
                    endpoint: settings.endpoint, model: settings.model, apiKey: settings.key, sharedExcerpt: excerpt,
                    reasoningEffort: settings.reasoningEffort, progress: settings.streaming == false ? nil : progress)
                guard !Task.isCancelled, requestID == token, pending === chat else { return }
                chat.partial = ""
                chat.history.append(ChatMessage(.assistant, answer))
                if chat.history.count > 60 { chat.history.removeFirst(chat.history.count - 60) }
                if UserDefaults.standard.bool(forKey: "island.preview") {
                    reminders.preview = String(answer.prefix(120)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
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
            if state == .active { phase = .connected }
            reminders.refresh(connections: online, phase: phase, alert: inBackground) {
                self.finishBackground(token)
            }
        }
    }

    private func recoverQuestion(_ chat: Conversation) {
        chat.partial = ""
        chat.excerpt = pendingExcerpt
        pendingExcerpt = nil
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
