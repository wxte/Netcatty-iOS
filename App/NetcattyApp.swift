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
    @Bindable var workspace: Workspace

    private var tabs: some View {
        TabView(selection: $workspace.tab) {
            HostsView()
                .tabItem { Label("主机", systemImage: "server.rack") }.tag(Workspace.Tab.hosts)
            TerminalScreen()
                .tabItem { Label("终端", systemImage: "terminal") }.tag(Workspace.Tab.terminal)
            FilesScreen()
                .tabItem { Label("文件", systemImage: "folder") }.tag(Workspace.Tab.files)
            ChatScreen()
                .tabItem { Label("Catty", systemImage: "sparkles") }.tag(Workspace.Tab.catty)
            NavigationStack { SettingsScreen() }
                .tabItem { Label("设置", systemImage: "gearshape") }.tag(Workspace.Tab.settings)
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
            .onChange(of: workspace.online) { workspace.refresh() }
            .onChange(of: island) { workspace.refresh() }
            .onChange(of: workspace.tab) { previous, _ in
                if previous == .terminal { _ = workspace.active?.terminal.resignFirstResponder() }
            }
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
            Text("从主机列表打开一个 SSH 会话。")
        } actions: {
            Button("选择主机") { model.tab = .hosts }.buttonStyle(.borderedProminent)
        }
    }
}

struct SessionPicker: View {
    @Environment(Workspace.self) private var model
    var body: some View {
        Menu {
            ForEach(model.sessions) { session in
                Button {
                    model.selection = session.id
                } label: {
                    Label(session.host.name + " · " + session.state.rawValue,
                          systemImage: model.selection == session.id ? "checkmark" : "terminal")
                }
            }
            Divider()
            Button("连接主机", systemImage: "plus") { model.tab = .hosts }
        } label: {
            HStack(spacing: 5) {
                Text(model.active?.host.name ?? "独立对话").lineLimit(1)
                Image(systemName: "chevron.down").font(.caption2.bold())
            }
        }
    }
}
