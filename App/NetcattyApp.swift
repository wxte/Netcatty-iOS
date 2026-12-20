import SwiftUI
import NetcattyCore

extension Color {
    static let clay = Color(red: 0.77, green: 0.36, blue: 0.21)
}

@main
struct NetcattyApp: App {
    @Environment(\.scenePhase) private var scene
    @State private var workspace = Workspace()
    @AppStorage("island") private var island = true

    var body: some Scene {
        WindowGroup {
            @Bindable var model = workspace
            TabView(selection: $model.tab) {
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
            .tint(.clay)
            .environment(workspace)
            .disabled(!workspace.loaded)
            .alert("Netcatty", isPresented: Binding(get: { workspace.problem != nil }, set: {
                if !$0 { workspace.problem = nil }
            })) {
                if !workspace.loaded { Button("重试") { workspace.load() } }
                Button("关闭", role: .cancel) {}
            } message: { Text(workspace.problem ?? "") }
            .onChange(of: scene, initial: true) { _, value in
                if value == .active { workspace.foreground() }
            }
            .onChange(of: workspace.online) { workspace.refresh() }
            .onChange(of: island) { workspace.refresh() }
            .onChange(of: workspace.tab) { previous, _ in
                if previous == .terminal { workspace.active?.terminal.resignFirstResponder() }
            }
            .overlay {
                if scene != .active {
                    ZStack {
                        Color(uiColor: .systemBackground).ignoresSafeArea()
                        Label("Netcatty", systemImage: "terminal.fill")
                            .font(.title2.bold()).foregroundStyle(.clay)
                    }.allowsHitTesting(false)
                }
            }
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
