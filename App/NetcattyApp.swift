import SwiftUI
import NetcattyCore

extension Color {
    static let clay = Color(red: 0.77, green: 0.36, blue: 0.21)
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
        .sheet(isPresented: $workspace.chatPresented) {
            ChatScreen().presentationDetents([.large, .fraction(0.68)]).presentationDragIndicator(.visible)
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
            .onChange(of: workspace.online) { workspace.refresh() }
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

struct ChooseHost: View {
    @Environment(Workspace.self) private var model
    var body: some View {
        ContentUnavailableView {
            Label("还没有连接", systemImage: "terminal")
        } description: {
            Text("从保险库打开一个会话。")
        } actions: {
            Button("选择主机") { model.tab = .hosts }.buttonStyle(.borderedProminent)
        }
    }
}

struct PageHeader<Trailing: View>: View {
    let title: String
    let trailing: Trailing
    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }
    var body: some View {
        HStack(spacing: 12) {
            Text(title).font(.headline).lineLimit(1).accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("page.title." + title)
            Spacer(minLength: 6)
            trailing
        }
        .padding(.horizontal, 16)
        .frame(height: 48)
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
            Button("连接主机", systemImage: "plus") { model.dismissChat(); model.tab = .hosts }
        } label: {
            HStack(spacing: 5) {
                Text(model.sessions.first(where: { $0.id == selected })?.host.name ?? (model.chatPresented ? "独立对话" : "选择会话")).lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.bold())
            }
        }
    }
}
