import SwiftUI
import NetcattyCore

@Observable @MainActor
final class Conversation: Identifiable {
    let id = UUID()
    var history: [ChatMessage] = []
    var draft = ""
    var excerpt: String?
    var problem: String?
}

@Observable @MainActor
final class Workspace {
    enum Tab { case hosts, terminal, files, catty, settings }
    var tab = Tab.hosts
    var profiles: [Profile] = []
    var sessions: [Session] = []
    var selection: UUID?
    var active: Session? { sessions.first { $0.id == selection } }
    var online: Int { sessions.filter { $0.state == .online }.count }
    var problem: String?
    var loaded = false
    var ai = AISettings()
    let general = Conversation()
    private var chats: [UUID: Conversation] = [:]
    var chat: Conversation { selection.flatMap { chats[$0] } ?? general }
    private(set) var pending: Conversation?
    private(set) var phase = Reminders.Phase.connected
    let reminders = Reminders()
    @ObservationIgnored private var reply: Task<Void, Never>?
    @ObservationIgnored private var background = UIBackgroundTaskIdentifier.invalid
    @ObservationIgnored private var pendingExcerpt: String?
    @ObservationIgnored private var deferredAlert = false

    func load() {
        guard !loaded else { return }
        do {
            profiles = try Vault.read("profiles") ?? []
            ai = try Vault.read("ai") ?? AISettings()
            loaded = true
        } catch { problem = error.localizedDescription }
    }

    func save(_ profile: Profile) throws {
        var next = profiles.filter { $0.id != profile.id }
        next.insert(profile, at: 0)
        try Vault.save(next, as: "profiles")
        profiles = next
    }

    func delete(_ profile: Profile) {
        do {
            let next = profiles.filter { $0.id != profile.id }
            try Vault.save(next, as: "profiles")
            profiles = next
            for session in sessions where session.host.id == profile.id { close(session) }
        } catch { problem = error.localizedDescription }
    }

    func open(_ profile: Profile, fontSize: Double) {
        let session = Session(profile.host, fontSize: fontSize)
        sessions.append(session)
        chats[session.id] = Conversation()
        selection = session.id
        tab = .terminal
        session.start(profile.credential)
    }

    func retry(_ session: Session, trust: String? = nil) {
        guard let profile = profiles.first(where: { $0.host == session.host }) else {
            problem = "主机资料已修改，请从主机列表重新连接。"
            return
        }
        session.start(profile.credential, accept: trust)
    }

    func close(_ session: Session) {
        if let chat = chats.removeValue(forKey: session.id), pending === chat { cancel() }
        session.dispose()
        sessions.removeAll { $0.id == session.id }
        if selection == session.id { selection = sessions.last?.id }
    }

    func foreground() {
        load()
        deferredAlert = false
        reminders.clear()
        if pending == nil { phase = .connected }
        refresh()
    }

    func enterBackground() {
        if deferredAlert {
            deferredAlert = false
            reminders.refresh(connections: online, phase: phase, alert: true)
        }
    }

    func refresh() {
        reminders.refresh(connections: online, phase: phase)
    }

    func configure(_ settings: AISettings) throws {
        _ = try CattyClient.url(settings.endpoint)
        guard !settings.model.isEmpty else { throw CattyError.configuration }
        try Vault.save(settings, as: "ai")
        if settings.endpoint != ai.endpoint || settings.key != ai.key || settings.model != ai.model {
            cancel()
            for chat in [general] + Array(chats.values) {
                chat.history = []
                chat.excerpt = nil
                chat.problem = nil
            }
        }
        ai = settings
    }

    func ask(_ chat: Conversation) {
        let question = chat.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, pending == nil, !ai.model.isEmpty else { return }
        let settings = ai, history = chat.history, excerpt = chat.excerpt
        deferredAlert = false
        pendingExcerpt = excerpt
        chat.problem = nil
        chat.draft = ""
        chat.excerpt = nil
        chat.history.append(ChatMessage(.user, question))
        pending = chat
        phase = .working
        refresh()
        background = UIApplication.shared.beginBackgroundTask(withName: "Catty") { [weak self] in
            Task { @MainActor in
                guard let self, self.pending === chat else { return }
                self.cancel(expired: true)
                chat.problem = "系统分配的后台时间已结束，请回到前台重试。"
            }
        }
        reply = Task {
            do {
                let answer = try await CattyClient().reply(to: question, history: history,
                    endpoint: settings.endpoint, model: settings.model, apiKey: settings.key, sharedExcerpt: excerpt)
                guard !Task.isCancelled, pending === chat else { return }
                chat.history.append(ChatMessage(.assistant, answer))
                if chat.history.count > 60 { chat.history.removeFirst(chat.history.count - 60) }
                phase = .finished
            } catch {
                guard !Task.isCancelled, pending === chat else { return }
                recoverQuestion(chat)
                chat.problem = error.localizedDescription
                phase = .failed
            }
            pending = nil
            pendingExcerpt = nil
            reply = nil
            let taskID = background
            background = .invalid
            let state = UIApplication.shared.applicationState
            let inBackground = state == .background
            deferredAlert = state == .inactive
            if state == .active { phase = .connected }
            reminders.refresh(connections: online, phase: phase, alert: inBackground) {
                if taskID != .invalid { UIApplication.shared.endBackgroundTask(taskID) }
            }
        }
    }

    private func recoverQuestion(_ chat: Conversation) {
        chat.excerpt = pendingExcerpt
        pendingExcerpt = nil
        if chat.history.last?.role == .user {
            let question = chat.history.removeLast().content
            if chat.draft.isEmpty { chat.draft = question }
        }
    }

    func cancel(expired: Bool = false) {
        guard let pending else { return }
        reply?.cancel()
        reply = nil
        recoverQuestion(pending)
        self.pending = nil
        if background != .invalid {
            UIApplication.shared.endBackgroundTask(background)
            background = .invalid
        }
        let shouldAlert = expired && UIApplication.shared.applicationState == .background
        phase = shouldAlert ? .failed : .connected
        reminders.refresh(connections: online, phase: phase, alert: shouldAlert)
    }
}
