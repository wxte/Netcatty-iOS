import SwiftUI
import NetcattyCore
@preconcurrency import SwiftTerm

@MainActor
@Observable final class Session: Identifiable {
    enum State: String {
        case connecting = "连接中", verifying = "核对指纹", online = "已连接", offline = "已断开"
    }

    let id = UUID()
    let host: NetcattyCore.Host
    let terminal: TerminalView
    private let bridge = TerminalBridge()
    private(set) var state = State.connecting
    private(set) var connection: Connection?
    var promptKey: String?
    var problem: String?
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var stdin: AsyncStream<TerminalInput>.Continuation?

    init(_ host: NetcattyCore.Host, fontSize: Double) {
        self.host = host
        terminal = TerminalView(frame: .zero, font: .monospacedSystemFont(ofSize: fontSize, weight: .regular))
        terminal.inputAccessoryView = nil
        terminal.caretColor = UIColor(red: 0.76, green: 0.36, blue: 0.22, alpha: 1)
        terminal.terminalDelegate = bridge
        bridge.emit = { [weak self] input in
            guard let self, self.state == .online else { return }
            self.stdin?.yield(input)
        }
    }

    var excerpt: String {
        if let selection = terminal.getSelection(), !selection.isEmpty { return String(selection.suffix(8000)) }
        let rows = terminal.terminalStateSnapshot().visibleRows.map(\.text)
        return String(rows.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines).suffix(8000))
    }

    func start(_ credential: Credential, accept key: String? = nil) {
        stop()
        let token = generation
        problem = nil
        state = .connecting
        let host = self.host
        job = Task { [weak self] in
            do {
                let entry = "host:" + host.endpoint
                if let key {
                    do { try Vault.save(key, as: entry, replace: false) }
                    catch {
                        guard let stored: String = try Vault.read(entry) else { throw error }
                        guard stored == key else { throw SSHFailure.changedHost }
                    }
                }
                let pin: String? = try Vault.read(entry)
                let link = try await Connection.connect(host: host, credential: credential, pinned: pin)
                guard let self, token == self.generation else { await link.close(); return }
                self.connection = link
                let (stream, input) = AsyncStream.makeStream(of: TerminalInput.self)
                self.stdin = input
                try await link.shell(cols: self.bridge.cols, rows: self.bridge.rows, inputs: stream) {
                    guard self.generation == token else { return }
                    self.state = .online
                    input.yield(.size(self.bridge.cols, self.bridge.rows))
                } receive: { bytes in
                    guard self.generation == token else { return }
                    self.terminal.feed(byteArray: bytes[...])
                }
                if token == self.generation { self.stop() }
            } catch {
                guard let self, token == self.generation else { return }
                self.stop()
                switch error {
                case SSHFailure.unknownHost(let key):
                    self.promptKey = key
                    self.state = .verifying
                case SSHFailure.changedHost:
                    self.problem = "主机密钥已变化，连接已阻止。请通过可信渠道核实后再到主机设置中重置指纹。"
                case SSHFailure.invalidKey:
                    self.problem = "请检查 OpenSSH Ed25519 私钥和口令。加密私钥支持 AES-CTR 格式。"
                case let error as Vault.Failure:
                    self.problem = error.localizedDescription
                default:
                    self.problem = "连接已结束。请检查网络、地址和登录凭据。"
                }
            }
        }
    }

    func stop() {
        generation = UUID()
        job?.cancel()
        job = nil
        stdin?.finish()
        stdin = nil
        if let connection { Task { await connection.close() } }
        connection = nil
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
