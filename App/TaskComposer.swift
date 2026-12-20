import SwiftUI
import NetcattyCore

struct TaskComposer: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    let chat: Conversation
    @State private var targets = Set<UUID>()
    @State private var panels = Set(CattyWorkflow.Template.health.panels)
    @State private var repeatSample = false
    @State private var prompt = ""
    @State private var didLoad = false
    private var online: [Session] { model.sessions.filter { $0.state == .online && $0.connection != nil } }
    private var sources: [Session] { online.filter { targets.contains($0.id) } }
    private var workflow: CattyWorkflow? {
        CattyWorkflow(targetCount: targets.count,
            panels: SystemPanel.allCases.filter(panels.contains), repeatSample: repeatSample)
    }
    private var count: Int { panels.count * targets.count * (repeatSample ? 2 : 1) }

    var body: some View {
        NavigationStack {
            Form {
                Section("检查方案") {
                    ForEach(CattyWorkflow.Template.allCases, id: \.self) { item in
                        Button {
                            panels = Set(item.panels)
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.rawValue).fontWeight(.medium).foregroundStyle(Color.primary)
                                    Text(item.panels.map(\.rawValue).joined(separator: " · "))
                                        .font(.footnote).foregroundStyle(Color.secondary)
                                }
                                Spacer()
                                Image(systemName: panels == Set(item.panels) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(Color.clay)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    DisclosureGroup("自选检查项（\(panels.count)）") {
                        ForEach(SystemPanel.allCases, id: \.self) { panel in
                            Toggle(panel.rawValue, isOn: Binding(get: { panels.contains(panel) }, set: { selected in
                                if selected { panels.insert(panel) } else { panels.remove(panel) }
                            }))
                        }
                    }
                    Toggle("间隔 5 秒再采样一次", isOn: $repeatSample)
                }
                Section("在线 SSH 会话（最多 6 个）") {
                    if online.isEmpty {
                        Text("请先连接一台 SSH 主机，再运行自动任务。").foregroundStyle(.secondary)
                    }
                    ForEach(online) { item in
                        Toggle(isOn: Binding(get: { targets.contains(item.id) }, set: { selected in
                            if selected { targets.insert(item.id) } else { targets.remove(item.id) }
                        })) {
                            VStack(alignment: .leading) {
                                Text(item.host.name)
                                Text(item.host.endpoint).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                        }.disabled(targets.count == 6 && !targets.contains(item.id))
                    }
                }
                Section {
                    TextField("比较各主机状态，按优先级列出异常与建议", text: $prompt, axis: .vertical)
                        .lineLimit(2...6)
                    ForEach(Array(sources.enumerated()), id: \.element.id) { index, item in
                        LabeledContent("主机 \(index + 1)", value: item.host.name)
                    }
                } header: { Text("汇总要求") } footer: {
                    Text("仅本次授权。点运行后，应用将连续读取所选数据，再发送脱敏摘要给 \(model.ai.displayName) 汇总。内容仍可能包含敏感信息，最多 24 步。")
                }
            }
            .safeAreaInset(edge: .bottom) {
                VStack {
                    if model.ai.model.isEmpty { Text("请先在 Catty 中配置模型。").font(.footnote) }
                    if count > CattyWorkflow.maximum { Text("请减少会话或检查项。").font(.footnote) }
                    Button {
                        guard let workflow, targets.count == sources.count, model.chat === chat else { return }
                        let text = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
                        let instruction = text.isEmpty ? "比较主机状态，按优先级列出异常与建议。" : text
                        model.ask(chat, workflow: workflow, targets: sources, taskPrompt: "自动任务 · \(targets.count) 台 · \(count) 步\n" + instruction)
                        dismiss()
                    } label: {
                        Label(count == 0 ? "运行任务" : "运行 \(count) 步", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }.buttonStyle(.borderedProminent).controlSize(.large)
                        .disabled(model.ai.model.isEmpty || workflow == nil || sources.count != targets.count ||
                                  model.pending != nil || chat.excerpt != nil)
                }.padding(.horizontal).padding(.vertical, 10).background(.bar)
            }
            .navigationTitle("自动任务").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            .onAppear {
                guard !didLoad else { return }
                didLoad = true
                if let session = model.chatSession, online.contains(where: { $0 === session }) { targets = [session.id] }
                prompt = chat.draft
            }
            .onChange(of: online.map(\.id)) { _, ids in targets.formIntersection(ids) }
        }
    }
}
