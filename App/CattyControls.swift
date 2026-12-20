import SwiftUI
import NetcattyCore

extension CattyMode {
    var displayName: String { self == .automatic ? "自动 · 自主排查" : rawValue }

    var symbol: String {
        switch self {
        case .suggest: return "text.bubble"
        case .confirm: return "hand.raised"
        case .readOnly: return "eye"
        case .automatic: return "sparkles"
        }
    }
}

struct CattySteps: View {
    let steps: [CattyStep]

    var body: some View {
        ForEach(Array(steps.enumerated()), id: \.element.id) { index, step in
            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: step.changesServer ? "hand.raised" : "doc.text.magnifyingglass")
                        .foregroundStyle(Color.clay).accessibilityHidden(true)
                    Text(verbatim: "\(index + 1). " + step.title)
                        .fontWeight(.medium).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Text(step.state.rawValue).foregroundStyle(step.state == .failed ? Color.red : Color.secondary)
                        .lineLimit(1).fixedSize()
                }
                if let command = step.command, !command.isEmpty {
                    if command.count > 120 || command.contains("\n") {
                        DisclosureGroup("查看诊断命令") { CattyCommand(command: command) }
                    } else {
                        CattyCommand(command: command)
                    }
                }
                if let preview = step.preview, !preview.isEmpty {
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

private struct CattyCommand: View {
    let command: String
    @State private var copied = false

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Text(verbatim: command).font(.caption.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                UIPasteboard.general.string = command
                copied = true
            } label: {
                Image(systemName: copied ? "checkmark" : "doc.on.doc").frame(width: 40, height: 40)
            }
            .accessibilityLabel(copied ? "命令已复制" : "复制诊断命令")
            .accessibilityIdentifier("catty.copyCommand")
            .task(id: copied) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(2)); copied = false } catch {}
            }
        }
        .padding(.leading, 10)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}

struct CattyAccess: View {
    @Environment(Workspace.self) private var model
    @Bindable var chat: Conversation
    let session: Session
    @AppStorage("catty.maxIterations") private var limit = 12
    @AppStorage("catty.timeout") private var timeout = 30

    private struct Request {
        let mode: CattyMode
        let generation: UUID
        let provider: UUID?
    }
    @State private var request: Request?

    private func choose(_ mode: CattyMode) {
        guard mode != chat.mode, model.pending == nil, model.chat === chat,
              session === model.chatSession, session.state == .online, session.connection != nil else { return }
        if mode == .suggest { chat.mode = mode }
        else { request = Request(mode: mode, generation: session.generation, provider: model.ai.providerID) }
    }

    private func explanation(_ mode: CattyMode) -> String {
        let description: String
        switch mode {
        case .automatic:
            description = "直接提问即可。Catty 会在当前 SSH 会话中执行内置诊断和经过验证的只读查询命令，根据结果选择下一步，无需复制或手动输入命令。重启容器仍需你确认。"
        case .readOnly:
            description = "Catty 可以连续查询当前主机的运行状态、磁盘、进程和服务等信息。只允许读取。"
        case .confirm:
            description = "每次读取数据或重启容器前，Catty 都会请你确认。"
        case .suggest:
            description = "只提供建议，不执行操作。"
        }
        return "\(session.host.name) · \(session.host.endpoint)\n\n" + description +
            "\n\n每次提问最多 \(limit) 步，单步超时 \(timeout) 秒。脱敏结果会发给 \(model.ai.displayName)，仍可能包含敏感信息。"
    }

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(CattyMode.allCases, id: \.rawValue) { mode in
                    Button { choose(mode) } label: {
                        Label(mode.displayName, systemImage: mode == chat.mode ? "checkmark" : mode.symbol)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: chat.mode.symbol).imageScale(.small)
                    Text(chat.mode.displayName).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.bold())
                }
                .padding(.horizontal, 10).padding(.vertical, 7)
                .foregroundStyle(Color.clay).background(Color.clay.opacity(0.12), in: Capsule())
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .accessibilityLabel("模式，" + chat.mode.displayName)
            .accessibilityHint("切换当前 SSH 会话的执行权限")
            .accessibilityIdentifier("catty.mode")
            .layoutPriority(1)
            if chat.mode == .suggest {
                Button { choose(.automatic) } label: {
                    ViewThatFits(in: .horizontal) {
                        Label("自主排查", systemImage: "sparkles").fixedSize()
                        Image(systemName: "sparkles").frame(width: 36)
                    }.frame(minHeight: 44)
                }
                .accessibilityLabel("开启自动 · 自主排查")
                .accessibilityIdentifier("catty.enableAutomatic")
            }
        }
        .disabled(model.pending != nil)
        .alert("开启" + (request?.mode.displayName ?? "当前模式") + "？",
               isPresented: showing($request), presenting: request) { selection in
            Button("为当前会话开启") {
                guard model.chat === chat, session === model.chatSession, session.state == .online,
                      session.connection != nil, session.generation == selection.generation,
                      model.ai.providerID == selection.provider, model.pending == nil else { return }
                chat.mode = selection.mode
            }
            Button("取消", role: .cancel) {}
        } message: { selection in
            Text(verbatim: explanation(selection.mode))
        }
    }
}

struct CattyApproval: View {
    @Environment(Workspace.self) private var model
    let chat: Conversation
    let session: Session
    let step: CattyStep

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: session.host.name + " · " + step.title)
                .font(.subheadline.bold()).fixedSize(horizontal: false, vertical: true)
            Text(step.changesServer ? "这会重启容器，服务可能暂时中断。" : "脱敏后的结果会发给当前模型。")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("拒绝") { model.decide(step, chat: chat, allow: false) }.buttonStyle(.bordered)
                Button("允许这一步") { model.decide(step, chat: chat, allow: true) }.buttonStyle(.borderedProminent)
            }.disabled(model.pending !== chat || chat.steps.last?.id != step.id)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.clay.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
        .accessibilityIdentifier("catty.approval")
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
