import SwiftUI
import NetcattyCore
@preconcurrency import SwiftTerm

@MainActor
@Observable final class Session: Identifiable {
    enum State: String {
        case connecting = "连接中", unlocking = "等待输入", verifying = "核对指纹", online = "已连接", offline = "已断开"
    }

    let id = UUID()
    let host: NetcattyCore.Host
    let terminal: SessionTerminal
    var forwards: [LocalForward] = []
    var readings: [ServerReading] = []
    var modifiers: Set<TerminalModifier> = []
    var pendingPaste: ClipboardPaste?
    var transferKeyboard = false
    @ObservationIgnored var requestedFiles = false
    private(set) var pendingStartup: String?
    private let bridge = TerminalBridge()
    @ObservationIgnored var onState: ((String) -> Void)?
    private(set) var state = State.connecting {
        didSet { if state != oldValue { onState?(state.rawValue) } }
    }
    private(set) var connection: Connection?
    @ObservationIgnored private var telnet: TelnetConnection?
    var promptKey: String?
    var problem: String?
    @ObservationIgnored var oneTimeSecret: String?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private(set) var generation = UUID()
    @ObservationIgnored private var stdin: AsyncStream<TerminalInput>.Continuation?

    init(_ host: NetcattyCore.Host, fontSize: Double) {
        self.host = host
        terminal = SessionTerminal(frame: .zero, font: .monospacedSystemFont(ofSize: fontSize, weight: .regular))
        terminal.session = self
        terminal.installPaneSelection()
        terminal.inputAccessoryView = nil
        terminal.changeScrollback(10_000)
        let accent = UIColor { traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(red: 0.24, green: 0.83, blue: 0.64, alpha: 1)
                : UIColor(red: 0.02, green: 0.49, blue: 0.37, alpha: 1)
        }
        terminal.selectionHandleColor = accent
        terminal.selectedTextForegroundColor = .black
        terminal.selectedTextBackgroundColor = UIColor(red: 0.67, green: 0.94, blue: 0.81, alpha: 1)
        terminal.caretColor = accent
        terminal.terminalDelegate = bridge
        bridge.emit = { [weak self] input in
            guard let self, self.state == .online else { return }
            self.stdin?.yield(input)
        }
    }

    var screenText: String {
        if let selection = terminal.getSelection(), !selection.isEmpty { return selection }
        let rows = terminal.terminalStateSnapshot().visibleRows.map(\.text)
        return rows.joined(separator: "\n").trimmingCharacters(in: .newlines)
    }

    var excerpt: String { String(screenText.suffix(8000)) }

    struct ClipboardPaste: Identifiable {
        let id = UUID()
        let text: String
        let generation: UUID
    }

    func pasteConfirmed(_ text: String, enter: Bool = false) {
        guard state == .online, !text.isEmpty else { return }
        modifiers.removeAll()
        let value = text.replacingOccurrences(of: "\r\n", with: "\n")
        let needsReturn = enter && (!value.hasSuffix("\n") && !value.hasSuffix("\r")
            || terminal.terminalStateSnapshot().bracketedPasteMode)
        terminal.pasteText(value)
        guard needsReturn else { return }
        // SwiftTerm 1.99.6 queues paste delivery on main, but send(txt:) is synchronous.
        // Enqueue Return behind the paste, and never forward it to a reconnected shell.
        let token = generation
        DispatchQueue.main.async { [weak self] in
            guard let self, self.generation == token, self.state == .online else { return }
            self.terminal.send(txt: "\r")
        }
    }

    func start(_ credential: Credential, accept key: String? = nil, via jump: [Profile] = []) {
        let host = self.host
        let temporary = oneTimeSecret
        stop()
        oneTimeSecret = temporary
        var resolved = credential
        if let temporary {
            if host.login == .ed25519 { resolved.passphrase = temporary }
            else { resolved.secret = temporary }
        }
        if host.transport == .ssh && host.login == .password && resolved.secret.isEmpty {
            state = .unlocking
            problem = nil
            return
        }
        let token = generation
        problem = nil
        state = .connecting
        job = Task { [weak self] in
            do {
                guard let self, token == self.generation else { return }
                let (stream, input) = AsyncStream.makeStream(of: TerminalInput.self)
                self.stdin = input
                let ready: @MainActor () -> Void = {
                    guard self.generation == token else { return }
                    self.oneTimeSecret = nil
                    self.state = .online
                    input.yield(.size(self.bridge.cols, self.bridge.rows))
                    if host.transport == .ssh, !host.startup.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.pendingStartup = host.startup
                    }
                }
                let receive: @MainActor ([UInt8]) -> Void = { bytes in
                    guard self.generation == token else { return }
                    self.terminal.feed(byteArray: bytes[...])
                }
                if host.transport == .telnet {
                    let link = try await TelnetConnection.connect(host: host)
                    guard token == self.generation else { await link.close(); return }
                    self.telnet = link
                    try await link.shell(cols: self.bridge.cols, rows: self.bridge.rows, inputs: stream,
                                         ready: ready, receive: receive)
                } else {
                    let entry = "host:" + host.endpoint
                    if let key {
                        do { try Vault.save(key, as: entry, replace: false) }
                        catch {
                            guard let stored: String = try Vault.read(entry) else { throw error }
                            guard stored == key else { throw SSHFailure.changedHost }
                        }
                    }
                    let pin: String? = try Vault.read(entry)
                    var jumpRoute: JumpRoute?
                    for profile in jump {
                        let pin: String? = try Vault.read("host:" + profile.host.endpoint)
                        jumpRoute = JumpRoute(host: profile.host, credential: profile.credential, pinned: pin, previous: jumpRoute)
                    }
                    let link = try await Connection.connect(host: host, credential: resolved, pinned: pin, jump: jumpRoute)
                    guard token == self.generation else { await link.close(); return }
                    self.connection = link
                    try await link.shell(cols: self.bridge.cols, rows: self.bridge.rows, inputs: stream,
                                         ready: ready, receive: receive)
                }
                if token == self.generation { self.stop() }
            } catch {
                guard let self, token == self.generation else { return }
                self.stop()
                switch error {
                case SSHFailure.untrustedJump:
                    self.problem = "请先单独连接并验证跳板机。"
                case SSHFailure.unknownHost(let key):
                    self.oneTimeSecret = temporary
                    self.promptKey = key
                    self.state = .verifying
                case SSHFailure.changedHost:
                    self.problem = "主机密钥已变化，连接已阻止。请通过可信渠道核实后再到主机设置中重置指纹。"
                case SSHFailure.invalidKey:
                    self.problem = "无法打开私钥。支持 OpenSSH Ed25519（加密请使用 AES-CTR）和未加密的 P-256、P-384、P-521 PEM。"
                    if host.login == .ed25519 { self.state = .unlocking }
                case let error as ProxyFailure:
                    self.problem = error.localizedDescription
                case let error as Vault.Failure:
                    self.problem = error.localizedDescription
                default:
                    self.problem = "连接已结束。请检查网络、地址和登录凭据。"
                }
            }
        }
    }

    func resolveStartup(_ run: Bool, for link: Connection) {
        guard state == .online, link === connection, let command = pendingStartup else { return }
        pendingStartup = nil
        if run {
            modifiers.removeAll()
            terminal.send(txt: command + (command.hasSuffix("\n") || command.hasSuffix("\r") ? "" : "\r"))
        }
    }

    func stop() {
        TerminalPicture.shared.stop(ifShowing: self)
        oneTimeSecret = nil
        pendingStartup = nil
        pendingPaste = nil
        transferKeyboard = false
        requestedFiles = false
        modifiers.removeAll()
        _ = terminal.resignFirstResponder()
        generation = UUID()
        readings.removeAll()
        forwards.forEach { $0.stop() }
        forwards.removeAll()
        job?.cancel()
        job = nil
        stdin?.finish()
        stdin = nil
        if let connection { Task { await connection.close() } }
        connection = nil
        if let telnet { Task { await telnet.close() } }
        telnet = nil
        state = .offline
        promptKey = nil
    }

    func dispose() {
        stop()
        _ = terminal.resignFirstResponder()
        terminal.terminalDelegate = nil
        Self.releaseRenderer(terminal)
    }

    private static func releaseRenderer(_ view: TerminalView) {
        if !view.updateUiClosed() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { releaseRenderer(view) }
        }
    }
}

@MainActor
private final class TerminalBridge: NSObject, TerminalViewDelegate {
    var emit: ((TerminalInput) -> Void)?
    var cols = 80
    var rows = 24

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        guard newCols > 0, newRows > 0 else { return }
        cols = newCols
        rows = newRows
        emit?(.size(cols, rows))
    }
    func send(source: TerminalView, data: ArraySlice<UInt8>) { emit?(.bytes(Array(data))) }
    func setTerminalTitle(source: TerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    func scrolled(source: TerminalView, position: Double) {}
    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    func clipboardRead(source: TerminalView) -> Data? { nil }
    func clipboardCopy(source: TerminalView, content: Data) {}
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {}
}
