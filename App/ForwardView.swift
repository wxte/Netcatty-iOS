import SwiftUI
import NetcattyCore

struct ForwardView: View {
    @Environment(\.dismiss) private var dismiss
    let session: Session
    @State private var local = ""
    @State private var remote = ""
    @State private var busy = false
    @State private var issue: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("连接", value: session.host.name)
                    TextField("本机端口，留空自动分配", text: $local).keyboardType(.numberPad)
                    TextField("服务器本地服务端口", text: $remote).keyboardType(.numberPad)
                    Button("启动本地转发") { start() }.disabled(session.state != .online || busy)
                    if let issue { Text(issue).foregroundStyle(.red) }
                } footer: {
                    Text("仅监听本机 127.0.0.1，目标为该 SSH 服务器上的 127.0.0.1。其他本机 App 也能连接此端口，请使用有访问控制的服务。断开会话即停止。")
                }
                Section("运行中") {
                    if session.forwards.isEmpty { Text("暂无转发").foregroundStyle(.secondary) }
                    ForEach(session.forwards) { item in
                        HStack {
                            Text("127.0.0.1:\(item.localPort) → \(item.servicePort)")
                                .font(.callout.monospacedDigit()).textSelection(.enabled)
                            Spacer()
                            Button("停止", role: .destructive) {
                                item.stop()
                                session.forwards.removeAll { $0.id == item.id }
                            }.buttonStyle(.borderless)
                        }
                    }
                }
            }
            .navigationTitle("端口转发").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() }.disabled(busy) }
            .interactiveDismissDisabled(busy)
        }
    }

    private func start() {
        guard let link = session.connection, let port = Int(remote), (1...65535).contains(port),
              let bind = Int(local.isEmpty ? "0" : local), bind == 0 || (1024...65535).contains(bind) else {
            issue = "本机端口可留空或填写 1024–65535，服务端口为 1–65535。"
            return
        }
        busy = true
        issue = nil
        Task {
            defer { busy = false }
            do {
                let item = try await link.forward(localPort: bind, servicePort: port)
                guard session.connection === link, session.state == .online else { item.stop(); return }
                session.forwards.append(item)
                local = ""
                remote = ""
            } catch { issue = "无法监听此端口，请检查会话状态或更换本机端口。" }
        }
    }
}
