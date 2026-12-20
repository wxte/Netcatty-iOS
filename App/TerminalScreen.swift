import SwiftUI
import class SwiftTerm.TerminalView
import NetcattyCore

private struct ScreenCopy: Identifiable { let id = UUID(); let text: String }

extension Workspace {
    func selectPane(_ session: Session) {
        guard tab == .terminal, !chatPresented, !switcherPresented, selection != session.id,
              sessions.contains(where: { $0 === session }) else { return }
        // Hand the keyboard to the selected pane only if the user had it open.
        session.transferKeyboard = active?.terminal.isFirstResponder == true && session.state == .online
        active?.modifiers.removeAll()
        selection = session.id
    }
}

struct TerminalScreen: View {
    @Environment(Workspace.self) private var model
    @State private var closing: Session?

    @State private var forwarding: Session?
    @State private var monitor: Session?
    @State private var snippets = false
    @State private var connectAfterSnippets = false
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
                                    model.selectPane(session)
                                } label: {
                                    Text(verbatim: session.host.name).font(.caption.bold()).lineLimit(1)
                                        .truncationMode(.middle).padding(.horizontal, 5)
                                        .frame(maxWidth: .infinity, minHeight: 32)
                                        .background(active.id == session.id ? Color.clay.opacity(0.18) : Color.secondary.opacity(0.1))
                                }
                                .accessibilityAddTraits(active.id == session.id ? .isSelected : [])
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
                        Button { model.fullScreen = false } label: {
                            ViewThatFits(in: .horizontal) {
                                Label("退出全屏", systemImage: "arrow.down.right.and.arrow.up.left").fixedSize()
                                Image(systemName: "arrow.down.right.and.arrow.up.left")
                            }
                            .frame(minWidth: 44, minHeight: 44)
                        }.accessibilityLabel("退出全屏")
                    }.padding(.horizontal)
                }
            } else {
                PageHeader("终端") { ChatButton() }
                ChooseHost()
            }
        }
        .background(Color(uiColor: model.active == nil ? .systemGroupedBackground : .systemBackground))
        .onChange(of: model.selection) { previous, _ in
            if let old = model.sessions.first(where: { $0.id == previous }) {
                old.modifiers.removeAll()
                old.transferKeyboard = false
                old.pendingPaste = nil
            }
            // A third tab temporarily covers the split. Returning to either pane restores it.
        }
        .onChange(of: model.sessions.map(\.id)) { _, ids in
            if !Set(split).isSubset(of: Set(ids)) { split = [] }
        }
        .onChange(of: model.chatPresented || model.switcherPresented) { _, opened in
            if opened { model.active?.modifiers.removeAll() }
        }
        .onChange(of: model.tab) {
            if model.tab != .terminal {
                for session in model.sessions {
                    session.modifiers.removeAll()
                    session.transferKeyboard = false
                    session.pendingPaste = nil
                    _ = session.terminal.resignFirstResponder()
                }
            }
        }
        .sheet(item: $forwarding) { ForwardView(session: $0) }
        .sheet(item: $monitor) { MonitorView(session: $0) }
        .sheet(isPresented: $snippets, onDismiss: {
            guard connectAfterSnippets else { return }
            connectAfterSnippets = false
            if model.tab == .terminal && !model.chatPresented { model.switcherPresented = true }
        }) {
            SnippetsView(onConnect: {
                connectAfterSnippets = true
                snippets = false
            })
        }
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
                Button {
                    model.releaseKeyboard()
                    model.switcherPresented = true
                } label: { Image(systemName: "plus").frame(width: 40, height: 44) }
                    .accessibilityLabel("新建或切换会话")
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
            Button { model.selectPane(session) } label: {
                HStack {
                    Circle().fill(session.state == .online ? Color.mint : Color.secondary).frame(width: 8, height: 8)
                    Text(verbatim: session.host.name).font(.subheadline.weight(.medium)).lineLimit(1)
                        .truncationMode(.middle).frame(maxWidth: 152).foregroundStyle(Color.primary)
                }.frame(minHeight: 40)
            }
            .accessibilityLabel("\(session.host.name)，\(session.state.rawValue)")
            .accessibilityAddTraits(active ? .isSelected : [])
            Button {
                closing = session
            } label: {
                Image(systemName: "xmark").font(.caption.bold()).frame(width: 32, height: 40)
                    .contentShape(Rectangle())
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
                    if model.sessions.count < 2 { Button("再连接一台主机") { model.switcherPresented = true } }
                }
            }
            if s.connection != nil && s.state == .online {
                Button("端口转发", systemImage: "arrow.left.arrow.right") { forwarding = s }
                Button("监控与系统管理", systemImage: "waveform.path.ecg") { monitor = s }
                Button("文件管理", systemImage: "folder") {
                    guard model.active === s else { return }
                    s.requestedFiles = true
                    model.tab = .files
                }
            }
            Button("命令片段", systemImage: "text.badge.plus") { snippets = true }
            Button("屏幕文本", systemImage: "doc.text") { snapshot = ScreenCopy(text: s.screenText) }
            if s.state == .online {
                Button(picture.hostID == s.id ? "停止画中画" : "画中画", systemImage: "pip") {
                    picture.toggle(s, workspace: model)
                }
            }
            Button("终端设置", systemImage: "slider.horizontal.3") { preferences = true }
            if s.state == .online { Button("断开连接", role: .destructive) { s.stop() } }
        } label: { Image(systemName: "ellipsis.circle").frame(width: 40, height: 44) }
            .accessibilityLabel("终端工具")
    }
}

struct TerminalPane: View {
    @Environment(Workspace.self) private var model
    @Bindable var session: Session
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("terminal.focus") private var focus = true
    @AppStorage("terminal.look") private var look = TerminalPalette.system.rawValue
    private var term: SessionTerminal { session.terminal }
    @State private var secret = ""
    @FocusState private var enteringSecret: Bool

    private func actions<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { content() }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 8) { content() }
        }
    }

    private var unlock: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Label(session.host.name, systemImage: "lock.shield").font(.headline)
                Text(session.host.endpoint).font(.caption.monospaced())
                if let detail = session.problem { Text(detail).font(.footnote).foregroundStyle(.secondary) }
                SecureField(session.host.login == .password ? "SSH 密码" : "私钥口令", text: $secret)
                    .textFieldStyle(.roundedBorder).focused($enteringSecret)
                    .onChange(of: enteringSecret) { _, typing in
                        if typing { model.selectPane(session) }
                    }
                    .onChange(of: model.selection) {
                        if model.active !== session { enteringSecret = false }
                    }
                Text("仅用于本次连接。需要保存时，请编辑主机或密钥。").font(.footnote).foregroundStyle(.secondary)
                actions {
                    Button("取消", role: .cancel) { secret = ""; session.stop() }
                    Button("继续连接") {
                        session.oneTimeSecret = secret
                        secret = ""
                        model.retry(session)
                    }.buttonStyle(.borderedProminent).disabled(secret.isEmpty)
                }
            }.padding(14)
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
                        actions {
                            Button("取消", role: .cancel) { session.stop() }.buttonStyle(.bordered)
                            Button("信任并连接") { model.retry(session, trust: key) }.buttonStyle(.borderedProminent)
                        }
                    }.padding(14)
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
                    ScrollView {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("启动命令").font(.caption.bold())
                            Text(verbatim: command).font(.footnote.monospaced()).fixedSize(horizontal: false, vertical: true)
                            actions {
                                Button("跳过") { session.resolveStartup(false, for: link) }
                                Button("确认执行") { session.resolveStartup(true, for: link) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }.frame(maxHeight: 144).scrollBounceBehavior(.basedOnSize)
                }
            }
        }
        .onChange(of: session.state == .online && session.pendingStartup == nil) { _, ready in
            if ready && focus { requestKeyboard() }
        }
        .onChange(of: session.transferKeyboard, initial: true) { _, transfer in
            guard transfer else { return }
            session.transferKeyboard = false
            requestKeyboard()
        }
        .sheet(item: $session.pendingPaste) { paste in pasteConfirmation(paste) }
    }

    private func pasteConfirmation(_ paste: Session.ClipboardPaste) -> some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: session.host.name + " · " + session.host.endpoint).font(.headline)
                    Text("粘贴换行符可能直接执行命令。请先核对目标会话和全部内容。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Text(verbatim: paste.text).font(.callout.monospaced())
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding()
            }
            .navigationTitle("粘贴多行文本？").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { session.pendingPaste = nil }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("粘贴") {
                        guard session.pendingPaste?.id == paste.id else { return }
                        session.pendingPaste = nil
                        guard session.generation == paste.generation, model.active === session, model.tab == .terminal,
                              !model.chatPresented, !model.switcherPresented else { return }
                        session.pasteConfirmed(paste.text)
                    }
                }
            }
        }
    }

    private func requestKeyboard() {
        let token = session.generation
        DispatchQueue.main.async {
            guard model.tab == .terminal, model.active === session, !model.chatPresented, !model.switcherPresented,
                  session.generation == token, session.state == .online, session.pendingStartup == nil,
                  session.pendingPaste == nil, !term.isFirstResponder, let window = term.window,
                  UIApplication.shared.applicationState == .active,
                  window.rootViewController?.presentedViewController == nil else { return }
            _ = term.becomeFirstResponder()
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
