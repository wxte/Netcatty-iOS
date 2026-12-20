import SwiftUI
import NetcattyCore

extension Color {
    static let clay = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(red: 0.24, green: 0.83, blue: 0.64, alpha: 1)
            : UIColor(red: 0.02, green: 0.49, blue: 0.37, alpha: 1)
    })
}

@main
struct NetcattyApp: App {
    @State private var workspace = Workspace()

    var body: some Scene {
        WindowGroup { RootView(workspace: workspace).environment(workspace) }
    }
}

private struct RootView: View {
    @Environment(\.scenePhase) private var scene
    @AppStorage("island") private var island = true
    @AppStorage("island.host") private var showName = false
    @AppStorage("island.preview") private var showPreview = false
    @Bindable var workspace: Workspace

    @AppStorage("appearance") private var appearance = "system"
    @State private var chatHeight = PresentationDetent.large
    @State private var opened: Set<Workspace.Tab> = [.hosts]
    private var pages: [(Workspace.Tab, String, String)] {
        [(.hosts, "保险库", "server.rack"), (.terminal, "终端", "terminal"),
         (.files, "文件", "folder"), (.snippets, "片段", "chevron.left.forwardslash.chevron.right"),
         (.settings, "设置", "gearshape.fill")]
    }

    private var navigation: some View {
        HStack(spacing: 1) {
            ForEach(pages, id: \.0) { item in
                let active = item.0 == workspace.tab
                Button {
                    if active { workspace.releaseKeyboard() }
                    else { workspace.tab = item.0 }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: item.2).font(.system(size: 18, weight: .semibold))
                            .frame(height: 22)
                        Text(item.1).font(.system(size: 11, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, minHeight: 49)
                    .foregroundStyle(active ? Color.clay : Color.secondary)
                    .background(active ? Color.clay.opacity(0.11) : Color.clear, in: Capsule())
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(item.1)
                .accessibilityIdentifier("nav." + item.0.rawValue)
                .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(.horizontal, 10).frame(height: 60).background(.bar)
    }

    // Keep each visited navigation hierarchy alive. Only the selected one accepts focus.
    @ViewBuilder private func layer<Content: View>(_ tab: Workspace.Tab, size: CGSize,
                                                  @ViewBuilder _ content: () -> Content) -> some View {
        let visible = workspace.tab == tab
        if opened.contains(tab) || visible {
            content()
                .frame(width: size.width, height: size.height, alignment: .top)
                .clipped()
                .overlay { if visible { PageBackground(terminal: tab == .terminal) } }
                .opacity(visible ? 1 : 0)
                .accessibilityHidden(!visible)
                .allowsHitTesting(visible)
                .zIndex(visible ? 1 : 0)
        }
    }

    private var tabs: some View {
        VStack(spacing: 0) {
            GeometryReader { box in
                ZStack(alignment: .top) {
                    layer(.hosts, size: box.size) { HostsView() }
                    layer(.terminal, size: box.size) { TerminalScreen() }
                    layer(.files, size: box.size) { FilesScreen() }
                    layer(.snippets, size: box.size) { SnippetsView() }
                    layer(.settings, size: box.size) {
                        NavigationStack {
                            VStack(spacing: 0) {
                                PageHeader("设置") { ChatButton() }
                                SettingsScreen()
                            }.toolbar(.hidden, for: .navigationBar)
                        }
                    }
                }
            }
            if !workspace.fullScreen || workspace.tab != .terminal {
                Divider()
                navigation
            }
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .onChange(of: workspace.tab) { _, page in opened.insert(page) }
        .preferredColorScheme(appearance == "dark" ? .dark : appearance == "light" ? .light : nil)
        .sheet(isPresented: $workspace.switcherPresented, onDismiss: {
            workspace.quickInput = ""
        }) { QuickSwitcher().presentationDetents([.large]) }
        .sheet(isPresented: $workspace.chatPresented, onDismiss: {
            chatHeight = .large
            if workspace.connectAfterChat {
                workspace.connectAfterChat = false
                workspace.switcherPresented = true
            }
        }) {
            ChatScreen().presentationDetents([.large, .fraction(0.68)], selection: $chatHeight).presentationDragIndicator(.visible)
        }
    }

    var body: some View {
        tabs
            .tint(Color.clay)
            .disabled(!workspace.loaded)
            .alert("Netcatty", isPresented: Binding(get: { workspace.problem != nil }, set: {
                if !$0 { workspace.problem = nil }
            })) {
                if !workspace.loaded { Button("重试") { workspace.load() } }
                Button("关闭", role: .cancel) {}
            } message: { Text(workspace.problem ?? "") }
            .onChange(of: scene, initial: true) { _, value in
                if value == .active { workspace.foreground() }
                if value == .background { workspace.enterBackground() }
            }
            .onOpenURL { workspace.handle($0) }
            .onChange(of: workspace.selection) { workspace.refresh() }
            .onChange(of: showName) { workspace.refresh() }
            .onChange(of: showPreview) { workspace.refresh() }
            .onChange(of: workspace.sessions.map { $0.state == .online ? $0.id : nil }) { workspace.refresh() }
            .onChange(of: island) { workspace.refresh() }
            .overlay { privacyCover }
    }

    @ViewBuilder private var privacyCover: some View {
        if scene != .active {
            ZStack {
                Color(uiColor: .systemBackground).ignoresSafeArea()
                Label("Netcatty", systemImage: "terminal.fill")
                    .font(.title2.bold()).foregroundStyle(Color.clay)
            }.allowsHitTesting(false)
        }
    }
}

struct EmptyPage: View {
    let symbol: String
    let title: String
    let subtitle: String
    let primary: String
    let action: () -> Void
    var secondary: String? = nil
    var more: (() -> Void)? = nil
    var controls: CGFloat = 0

    var body: some View {
        GeometryReader { box in
            ScrollView {
                VStack(spacing: 0) {
                    Image(systemName: symbol).font(.system(size: 40, weight: .medium))
                        .frame(height: 58).foregroundStyle(.secondary).accessibilityHidden(true)
                    Text(title).font(.title2.bold()).multilineTextAlignment(.center)
                        .padding(.top, 7)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center).frame(minHeight: 48, alignment: .top).padding(.top, 5)
                    Button(primary, action: action).buttonStyle(.borderedProminent)
                        .frame(minHeight: 44)
                    Group {
                        if let secondary, let more { Button(secondary, action: more) }
                        else { Color.clear }
                    }.frame(height: 42)
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: .infinity, minHeight: max(0, box.size.height - controls))
            }.scrollBounceBehavior(.basedOnSize)
        }
    }
}

struct ChooseHost: View {
    @Environment(Workspace.self) private var model
    var body: some View {
        EmptyPage(symbol: "terminal", title: "还没有连接", subtitle: "从保险库打开 SSH 或 Telnet 会话。",
                  primary: "选择主机或快速连接", action: { model.switcherPresented = true })
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    let trailing: Trailing
    @State private var workspaceMenu = false
    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.headline).lineLimit(1).minimumScaleFactor(0.8).layoutPriority(1).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("page.title." + title)
            if title == "保险库" {
                Button { workspaceMenu = true } label: {
                    Image(systemName: "sidebar.left").frame(width: 34, height: 44)
                }.accessibilityLabel("工作区").accessibilityIdentifier("vault.menu")
                    .sheet(isPresented: $workspaceMenu) { VaultMenu() }
            }
            Spacer(minLength: 6)
            trailing
        }
        .padding(.horizontal, 16)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .frame(minHeight: 48)
        .background(.bar)
        Divider()
    }
}

struct ChatButton: View {
    @Environment(Workspace.self) private var model
    var body: some View {
        Button { model.tab = .catty } label: {
            Image(systemName: "sparkles").frame(width: 36, height: 44)
        }.accessibilityLabel("Catty").accessibilityIdentifier("open.chat")
    }
}

struct SessionPicker: View {
    var sshOnly = false
    var onConnect: (() -> Void)? = nil
    @Environment(Workspace.self) private var model
    private var selected: UUID? { model.chatPresented ? model.chatTarget : model.selection }
    var body: some View {
        Menu {
            if model.chatPresented {
                Button("独立对话", systemImage: "sparkles") { model.chooseChat(nil) }
            }
            ForEach(model.sessions.filter { !sshOnly || ($0.connection != nil && $0.state == .online) }) { session in
                Button {
                    if model.chatPresented { model.chooseChat(session.id) }
                    else { model.selection = session.id }
                } label: {
                    Label(session.host.name + " · " + session.state.rawValue,
                          systemImage: selected == session.id ? "checkmark" : "terminal")
                }
            }
            Divider()
            Button("连接主机", systemImage: "plus") {
                if let onConnect { onConnect() }
                else if model.chatPresented {
                    model.connectAfterChat = true
                    model.dismissChat()
                } else { model.switcherPresented = true }
            }
        } label: {
            HStack(spacing: 5) {
                Text(model.sessions.first(where: { $0.id == selected })?.host.name ?? (model.chatPresented ? "独立对话" : "选择会话")).lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").font(.caption2.bold())
            }.frame(maxWidth: model.chatPresented ? 96 : 145, alignment: .leading)
        }
    }
}
