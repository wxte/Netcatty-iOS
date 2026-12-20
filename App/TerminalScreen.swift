import SwiftUI
import class SwiftTerm.TerminalView
import NetcattyCore

struct TerminalScreen: View {
    @Environment(Workspace.self) private var model
    @State private var closing: Session?

    var body: some View {
        if let active = model.active {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Button { model.tab = .hosts } label: {
                        Image(systemName: "plus").frame(width: 36, height: 44)
                    }.accessibilityLabel("新建会话")
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(model.sessions) { session in
                                    HStack(spacing: 6) {
                                        Button {
                                            _ = active.terminal.resignFirstResponder()
                                            model.selection = session.id
                                        } label: {
                                            HStack {
                                                Circle().fill(session.state == .online ? Color.mint : Color.secondary)
                                                    .frame(width: 8, height: 8)
                                                Text(session.host.name).font(.subheadline.weight(.medium))
                                                    .foregroundStyle(Color.primary).lineLimit(1)
                                            }.padding(.vertical, 9)
                                        }
                                        Button {
                                            if session.state == .offline { model.close(session) }
                                            else { closing = session }
                                        } label: {
                                            Image(systemName: "xmark").font(.caption.bold()).frame(width: 26, height: 32)
                                        }.accessibilityLabel("关闭 \(session.host.name)")
                                    }
                                    .padding(.leading, 13).padding(.trailing, 4)
                                    .background(session.id == active.id ? Color.clay.opacity(0.13) : Color.clear,
                                                in: Capsule()).id(session.id)
                                }
                            }
                        }
                        .onChange(of: active.id, initial: true) { reader.scrollTo(active.id, anchor: .center) }
                    }
                    Button { model.tab = .catty } label: {
                        Image(systemName: "sparkles").frame(width: 38, height: 44)
                    }.accessibilityLabel("询问 Catty")
                }
                .padding(.horizontal, 5).padding(.vertical, 2)
                .background(.bar)
                Divider()
                TerminalPane(session: active).id(active.id)
            }
            .alert("关闭会话？", isPresented: Binding(get: { closing != nil }, set: {
                if !$0 { closing = nil }
            }), presenting: closing) { session in
                Button("断开并关闭", role: .destructive) { model.close(session) }
                Button("取消", role: .cancel) {}
            } message: { session in Text("将断开 \(session.host.name) 并清除此会话的本地聊天记录。") }
        } else { ChooseHost() }
    }
}

struct TerminalPane: View {
    @Environment(Workspace.self) private var model
    let session: Session
    @AppStorage("fontSize") private var fontSize = 13.0
    private var term: TerminalView { session.terminal }
    private let keys = [("Esc", "\u{1B}"), ("Tab", "\t"), ("Ctrl+C", "\u{03}"), ("↑", "\u{1B}[A"),
                        ("↓", "\u{1B}[B"), ("←", "\u{1B}[D"), ("→", "\u{1B}[C"), ("|", "|"),
                        ("Ctrl+D", "\u{04}"), ("Ctrl+L", "\u{0C}"), ("Ctrl+Z", "\u{1A}")]

    var body: some View {
        VStack(spacing: 0) {
            if session.state == .verifying, let key = session.promptKey {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        Label("首次连接", systemImage: "lock.shield").font(.title3.bold())
                        Text(session.host.endpoint).font(.headline)
                        Text("请通过可信渠道核对服务器的 SSH 主机密钥指纹。确认后，本机会记住这个指纹。")
                            .foregroundStyle(.secondary)
                        Text(SSHFailure.fingerprint(key)).font(.callout.monospaced()).textSelection(.enabled)
                            .padding().background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                        HStack {
                            Button("取消", role: .cancel) { session.stop() }.buttonStyle(.bordered)
                            Button("信任并连接") { model.retry(session, trust: key) }.buttonStyle(.borderedProminent)
                        }
                    }.padding(24)
                }
            } else {
                if session.state != .online {
                    HStack(spacing: 12) {
                        if session.state == .connecting { ProgressView() }
                        Text(session.problem ?? session.state.rawValue).font(.footnote)
                        Spacer()
                        if session.state == .offline {
                            Button("重连") { model.retry(session) }.fixedSize()
                        } else {
                            Button("取消") { session.stop() }
                        }
                    }.padding(12).background(Color.clay.opacity(0.08))
                }
                TerminalSurface(terminal: term, fontSize: fontSize)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(session.state == .online)
                    .padding(.horizontal, 5).padding(.top, 5)
                    .background(Color(uiColor: .systemBackground))
                if session.state == .online {
                    HStack(spacing: 6) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 5) {
                                ForEach(keys, id: \.0) { key in
                                    Button(key.0) { term.send(txt: key.1) }
                                        .font(.subheadline.weight(.medium))
                                        .frame(minWidth: 43, minHeight: 36)
                                        .padding(.horizontal, 5)
                                        .background(Color(uiColor: .secondarySystemFill), in: RoundedRectangle(cornerRadius: 9))
                                }
                            }
                        }
                        Divider().frame(height: 24)
                        Button { term.paste(nil) } label: {
                            Image(systemName: "doc.on.clipboard").frame(width: 36, height: 40)
                        }.accessibilityLabel("粘贴")
                        Button {
                            if term.isFirstResponder { _ = term.resignFirstResponder() }
                            else { _ = term.becomeFirstResponder() }
                        } label: {
                            Image(systemName: "keyboard").frame(width: 36, height: 40)
                        }.accessibilityLabel("切换键盘")
                    }
                    .buttonStyle(.plain).padding(.horizontal, 8).padding(.vertical, 5)
                }
            }
        }
        .onChange(of: session.state, initial: true) {
            if session.state == .online {
                DispatchQueue.main.async {
                    if model.tab == .terminal, model.selection == session.id, session.state == .online {
                        _ = term.becomeFirstResponder()
                    }
                }
            } else { _ = term.resignFirstResponder() }
        }
    }
}

private struct TerminalSurface: UIViewRepresentable {
    let terminal: TerminalView
    let fontSize: Double

    func makeUIView(context: Context) -> TerminalView { terminal }
    func updateUIView(_ view: TerminalView, context: Context) {
        if view.font.pointSize != fontSize {
            view.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }
    }
}
