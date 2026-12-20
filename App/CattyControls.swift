import SwiftUI
import NetcattyCore

struct CattySteps: View {
    let steps: [CattyStep]
    var body: some View {
        ForEach(steps) { step in
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Image(systemName: step.changesServer ? "hand.raised" : "doc.text.magnifyingglass")
                    Text(step.title).fontWeight(.medium)
                    Spacer()
                    Text(step.state.rawValue).foregroundStyle(.secondary)
                }
                if let preview = step.preview {
                    DisclosureGroup("查看脱敏输出") {
                        Text(verbatim: preview).font(.caption.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            .font(.footnote).padding(10)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

struct CattyAccess: View {
    @Environment(Workspace.self) private var model
    @Bindable var chat: Conversation
    let session: Session
    @State private var request: CattyMode?
    private var waiting: CattyStep? {
        guard model.pending === chat, let item = chat.steps.last, item.state == .confirming else { return nil }
        return item
    }

    var body: some View {
        VStack(spacing: 6) {
            if let step = waiting {
                Text(session.host.name + " · " + step.title).font(.subheadline.bold()).lineLimit(3)
                Text(step.changesServer ? "会改变服务器状态，重启期间服务可能暂时中断。" : "这一步的脱敏结果会发送给当前模型。")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("拒绝") { model.decide(step, chat: chat, allow: false) }.buttonStyle(.bordered)
                    Button("允许这一步") { model.decide(step, chat: chat, allow: true) }.buttonStyle(.borderedProminent)
                }
            } else if session.state == .online && session.connection != nil {
                HStack {
                    Text("执行权限").foregroundStyle(.secondary)
                    Spacer()
                    Menu {
                        ForEach(CattyMode.allCases, id: \.rawValue) { mode in
                            Button(mode.rawValue) {
                                if mode == .suggest { chat.mode = mode }
                                else { request = mode }
                            }
                        }
                    } label: { Label(chat.mode.rawValue, systemImage: "chevron.up.chevron.down") }
                    .disabled(model.pending != nil)
                }.font(.footnote)
            }
        }.padding(.horizontal, 16)
        .alert("为当前会话开启工具？", isPresented: showing($request), presenting: request) { mode in
            Button("开启" + mode.rawValue) {
                guard model.chat === chat, session === model.chatSession, session.state == .online,
                      model.pending == nil else { return }
                chat.mode = mode
            }
            Button("取消", role: .cancel) {}
        } message: { mode in
            Text("\(session.host.name) · \(mode.rawValue)\n" +
                 (mode == .confirm ? "每次操作都会请求确认。" : "Catty 可自动查询本机状态、进程、容器和服务等信息。") +
                 (mode.permitsChanges ? "可申请重启本轮查到的容器，执行前仍需确认。" : "仅允许读取。") +
                 "每轮最多 8 步，脱敏后的输出将交给当前模型，仍可能含有敏感信息。")
        }
    }
}

extension AISettings {
    var displayName: String {
        if let name = providerName, !name.isEmpty { return name }
        return URL(string: endpoint)?.host ?? endpoint
    }
    var standalone: AISettings {
        var item = self
        item.otherProviders = nil
        return item
    }
}

struct CattyProviders: View {
    @Environment(Workspace.self) private var model
    @Binding var draft: AISettings
    @Binding var original: AISettings
    let reset: () -> Void
    @State private var removing: AISettings?
    @State private var error: String?
    var body: some View {
        Section {
            Menu {
                Button("新建服务商", systemImage: "plus") {
                    reset()
                    draft = AISettings()
                    draft.providerID = UUID()
                }
                ForEach(model.savedProviders, id: \.providerID) { item in
                    Button(item.displayName + " · " + item.model) { reset(); draft = item }
                }
            } label: {
                LabeledContent("切换或添加", value: draft.displayName)
            }
            TextField("服务商名称（可选）", text: Binding(get: { draft.providerName ?? "" }, set: { draft.providerName = $0 }))
            if let id = draft.providerID, id != model.ai.providerID, model.savedProviders.contains(where: { $0.providerID == id }) {
                Button("移除此配置", role: .destructive) { removing = draft }
            }
            if let error { Text(error).foregroundStyle(.red) }
        } header: { Text("服务商") } footer: {
            Text("选择后点保存启用。各服务商的密钥和模型列表独立保存在钥匙串。切换服务商会清空未存档的对话。")
        }.alert("移除服务商？", isPresented: showing($removing), presenting: removing) { item in
            Button("移除", role: .destructive) {
                do {
                    try model.removeProvider(item)
                    original = model.ai
                    draft = model.ai
                    reset()
                } catch { self.error = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        }
    }
}
