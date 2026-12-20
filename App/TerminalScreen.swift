import SwiftUI
import class SwiftTerm.TerminalView
import NetcattyCore

private struct ScreenCopy: Identifiable { let id = UUID(); let text: String }

struct TerminalScreen: View {
    @Environment(Workspace.self) private var model
    @State private var closing: Session?

    @State private var forwarding: Session?
    @State private var monitor: Session?
    @State private var snippets = false
    @State private var preferences = false
    @State private var snapshot: ScreenCopy?
    @State private var split: [UUID] = []
    @State private var horizontal = false
    @ObservedObject private var picture = TerminalPicture.shared

    private var displayed: [Session] {
        guard let active = model.active else { return [] }
        let panes = split.compactMap { id in model.sessions.first { $0.id == id } }
        return panes.count == 2 && split.contains(active.id) ? panes : [active]
    }

    var body: some View {
        VStack(spacing: 0) {
            if let active = model.active {
                if !model.fullScreen { header(active) }
                let layout = horizontal ? AnyLayout(HStackLayout(spacing: 1)) : AnyLayout(VStackLayout(spacing: 1))
                layout {
                    ForEach(displayed) { session in
                        VStack(spacing: 0) {
                            if displayed.count == 2 {
                                Button {
                                    model.selection = session.id
                                } label: {
                                    Text(session.host.name).font(.caption.bold())
                                        .frame(maxWidth: .infinity, minHeight: 27)
                                        .background(active.id == session.id ? Color.clay.opacity(0.18) : Color.secondary.opacity(0.1))
                                }
                            }
                            TerminalPane(session: session)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
                    }
                }
                if active.state == .online { TerminalKeyBar(session: active) }
                if model.fullScreen {
                    HStack {
                        ChatButton()
                        Spacer()
                        tools(active)
                        Button("退出全屏", systemImage: "arrow.down.right.and.arrow.up.left") { model.fullScreen = false }
                    }.padding(.horizontal)
                }
            } else {
                PageHeader("终端") { ChatButton() }
                ChooseHost()
            }
        }
        .background(Color(uiColor: model.active == nil ? .systemGroupedBackground : .systemBackground))
        .onChange(of: model.selection) {
            if !split.contains(where: { $0 == model.selection }) { split = [] }
        }
        .onChange(of: model.sessions.map(\.id)) { _, ids in
            if !Set(split).isSubset(of: Set(ids)) { split = [] }
        }
        .onChange(of: model.tab) {
            if model.tab != .terminal {
                for session in model.sessions {
                    session.modifiers.removeAll()
                    _ = session.terminal.resignFirstResponder()
                }
            }
        }
        .sheet(item: $forwarding) { ForwardView(session: $0) }
        .sheet(item: $monitor) { MonitorView(session: $0) }
        .sheet(isPresented: $snippets) { SnippetsView() }
        .sheet(isPresented: $preferences) { NavigationStack { TerminalPreferences() } }
        .sheet(item: $snapshot) { session in
            NavigationStack {
                ScrollView([.horizontal, .vertical]) {
                    Text(verbatim: session.text).font(.callout.monospaced()).textSelection(.enabled).padding()
                }.navigationTitle("选区或当前屏幕").navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    Button("复制全部") { UIPasteboard.general.string = session.text }
                    Button("完成") { snapshot = nil }
                }
            }
        }
        .alert("关闭会话？", isPresented: showing($closing), presenting: closing) { session in
            Button("断开并关闭", role: .destructive) { model.close(session) }
            Button("取消", role: .cancel) {}
        } message: { session in Text("将断开 \(session.host.name) 并清除未存档的对话。") }
    }

    private func header(_ active: Session) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                Button { model.tab = .hosts } label: { Image(systemName: "plus").frame(width: 36, height: 44) }
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(model.sessions) { session in
                                chip(session, active: active.id == session.id)
                            }
                        }
                    }.onChange(of: active.id, initial: true) { reader.scrollTo(active.id, anchor: .center) }
                }
                ChatButton()
                tools(active)
            }.padding(.horizontal, 6).frame(height: 48).background(.bar)
            Divider()
        }
    }

    private func chip(_ session: Session, active: Bool) -> some View {
        HStack(spacing: 5) {
            Button { model.selection = session.id } label: {
                HStack {
                    Circle().fill(session.state == .online ? Color.mint : Color.secondary).frame(width: 8, height: 8)
                    Text(session.host.name).font(.subheadline.weight(.medium)).lineLimit(1)
                        .foregroundStyle(Color.primary)
                }.padding(.vertical, 9)
            }
            Button {
                closing = session
            } label: {
                Image(systemName: "xmark").font(.caption.bold()).frame(width: 26, height: 32)
            }.accessibilityLabel("关闭 \(session.host.name)")
        }
        .padding(.leading, 12).padding(.trailing, 4)
        .background(active ? Color.clay.opacity(0.13) : Color.clear, in: Capsule())
        .id(session.id).draggable(session.id.uuidString)
        .dropDestination(for: String.self) { values, _ in
            guard let id = values.first, let from = model.sessions.firstIndex(where: { $0.id.uuidString == id }),
                  let to = model.sessions.firstIndex(where: { $0.id == session.id }), from != to else { return false }
            model.sessions.move(fromOffsets: IndexSet(integer: from), toOffset: to > from ? to + 1 : to)
            return true
        }
    }

    private func tools(_ s: Session) -> some View {
        Menu {
            Button(model.fullScreen ? "退出全屏" : "全屏", systemImage: "viewfinder") { model.fullScreen.toggle() }
            if displayed.count == 2 {
                Button("切换分屏方向", systemImage: "rectangle.split.2x1") { horizontal.toggle() }
                Button("结束分屏") { split = [] }
            } else {
                Menu("分屏") {
                    ForEach(model.sessions.filter { $0.id != s.id }) { other in
                        Button("左右 · " + other.host.name) { horizontal = true; split = [s.id, other.id] }
                        Button("上下 · " + other.host.name) { horizontal = false; split = [s.id, other.id] }
                    }
                    if model.sessions.count < 2 { Button("再连接一台主机") { model.tab = .hosts } }
                }
            }
            if s.connection != nil && s.state == .online {
                Button("端口转发", systemImage: "arrow.left.arrow.right") { forwarding = s }
                Button("监控与系统管理", systemImage: "waveform.path.ecg") { monitor = s }
                Button("文件管理", systemImage: "folder") { model.tab = .files }
            }
            Button("命令片段", systemImage: "text.badge.plus") { snippets = true }
            Button("屏幕文本", systemImage: "doc.text") { snapshot = ScreenCopy(text: s.excerpt) }
            if s.state == .online {
                Button(picture.hostID == s.id ? "停止画中画" : "画中画", systemImage: "pip") {
                    picture.toggle(s, workspace: model)
                }
            }
            Button("终端设置", systemImage: "slider.horizontal.3") { preferences = true }
            if s.state == .online { Button("断开连接", role: .destructive) { s.stop() } }
        } label: { Image(systemName: "ellipsis.circle").frame(width: 36, height: 44) }
    }
}

struct TerminalPane: View {
    @Environment(Workspace.self) private var model
    let session: Session
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("terminal.focus") private var focus = true
    @AppStorage("terminal.look") private var look = TerminalPalette.system.rawValue
    private var term: SessionTerminal { session.terminal }
    @State private var secret = ""
    private var unlock: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(session.host.name, systemImage: "lock.shield").font(.headline)
                Text(session.host.endpoint).font(.caption.monospaced())
                if let detail = session.problem { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                SecureField(session.host.login == .password ? "SSH 密码" : "私钥口令", text: $secret)
                    .textFieldStyle(.roundedBorder)
                Text("仅用于本次连接。需要保存时，请编辑主机或密钥。").font(.footnote).foregroundStyle(.secondary)
                HStack {
                    Button("取消", role: .cancel) { secret = ""; session.stop() }
                    Spacer()
                    Button("继续连接") {
                        session.oneTimeSecret = secret
                        secret = ""
                        model.retry(session)
                    }.buttonStyle(.borderedProminent).disabled(secret.isEmpty)
                }
            }.padding(20)
        }.onDisappear { secret = "" }
    }

    var body: some View {
        VStack(spacing: 0) {
            if session.state == .unlocking { unlock }
            else if session.state == .verifying, let key = session.promptKey {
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
                    .background(Color(uiColor: (TerminalPalette(rawValue: look) ?? .system).colors.0))
                if let command = session.pendingStartup, let link = session.connection {
                    VStack(alignment: .leading) {
                        Text("启动命令").font(.caption.bold())
                        ScrollView { Text(verbatim: command).font(.footnote.monospaced()) }.frame(maxHeight: 68)
                        HStack {
                            Button("跳过") { session.resolveStartup(false, for: link) }
                            Spacer()
                            Button("确认执行") { session.resolveStartup(true, for: link) }
                        }
                    }.padding(12)
                }
            }
        }
        .onChange(of: session.state) {
            guard session.state == .online, focus, session.pendingStartup == nil else { return }
            DispatchQueue.main.async {
                if model.tab == .terminal, model.selection == session.id, !model.chatPresented,
                   session.state == .online, term.window != nil, UIApplication.shared.applicationState == .active,
                   term.window?.rootViewController?.presentedViewController == nil {
                    _ = term.becomeFirstResponder()
                }
            }
        }
    }
}

private struct TerminalSurface: UIViewRepresentable {
    @Environment(Workspace.self) private var model
    @Environment(\.colorScheme) private var scheme
    @AppStorage("terminal.look") private var look = TerminalPalette.system.rawValue
    @AppStorage("terminal.secure") private var secure = false
    @AppStorage("terminal.mouse") private var mouse = true
    let terminal: SessionTerminal
    let fontSize: Double
    func makeUIView(context: Context) -> SessionTerminal {
        terminal.workspace = model
        return terminal
    }
    func updateUIView(_ view: SessionTerminal, context: Context) {
        if view.font.pointSize != fontSize {
            view.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        }
        view.allowMouseReporting = mouse
        if view.isSecureTextEntry != secure { view.isSecureTextEntry = secure; view.reloadInputViews() }
        let style = UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)
        let pair = (TerminalPalette(rawValue: look) ?? .system).colors
        let bg = pair.0.resolvedColor(with: style), fg = pair.1.resolvedColor(with: style)
        if view.nativeBackgroundColor != bg { view.nativeBackgroundColor = bg }
        if view.nativeForegroundColor != fg { view.nativeForegroundColor = fg }
    }
}
