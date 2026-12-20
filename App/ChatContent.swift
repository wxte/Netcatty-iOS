import SwiftUI
import NetcattyCore
import class SwiftTerm.TerminalView

struct SavedChat: Identifiable, Codable {
    var id = UUID()
    var saved = Date()
    var history: [ChatMessage]
    var endpoint: String

    @MainActor static func save(_ chat: Conversation, automatic: Bool = false) throws {
        let settings: AISettings? = try Vault.read("ai")
        var item = SavedChat(history: chat.history, endpoint: settings?.endpoint ?? "")
        var items: [SavedChat] = try Vault.read("savedChats") ?? []
        if automatic {
            item.id = chat.id
            items.removeAll { $0.id == item.id }
        }
        items.insert(item, at: 0)
        try Vault.save(items, as: "savedChats")
    }
}

struct SavedChatsView: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var entries: [SavedChat] = []
    @State private var error: String?
    @State private var restore: SavedChat?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(entries) { item in
                        NavigationLink {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 15) {
                                    ForEach(item.history) { message in
                                        Text(message.role == .user ? "你" : "Catty").font(.footnote.bold()).foregroundStyle(Color.clay)
                                        if let steps = message.steps { CattySteps(steps: steps) }
                                        Text(verbatim: message.content).textSelection(.enabled)
                                    }
                                }.padding()
                            }
                            .toolbar {
                                Button("继续对话") { restore = item }
                                    .disabled(model.pending != nil || model.ai.endpoint != item.endpoint)
                            }
                        } label: {
                            VStack(alignment: .leading) {
                                Text(verbatim: item.history.first?.content ?? "").lineLimit(2)
                                Text(item.saved.formatted()).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }.onDelete { indices in
                        var copy = entries
                        copy.remove(atOffsets: indices)
                        do { try Vault.save(copy, as: "savedChats"); entries = copy }
                        catch { self.error = error.localizedDescription }
                    }
                } footer: { Text("记录仅保存在本机钥匙串。向左滑动可删除。切换服务地址后仅可查看。") }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle("本机记录").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("完成") { dismiss() } }
            .onAppear {
                do { entries = try Vault.read("savedChats") ?? [] }
                catch { self.error = error.localizedDescription }
            }
            .alert("替换当前独立对话？", isPresented: showing($restore), presenting: restore) { item in
                Button("继续") {
                    guard model.pending == nil, model.ai.endpoint == item.endpoint else { return }
                    model.chooseChat(nil)
                    model.general.history = item.history
                    model.general.draft = ""
                    model.general.problem = nil
                    model.general.excerpt = nil
                    dismiss()
                }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

struct CattyAnswer: View {
    @Environment(Workspace.self) private var model
    let answer: String
    let chat: Conversation
    @State private var proposal: Proposal?
    private struct Proposal: Identifiable {
        let id = UUID()
        let session: Session
        let link: Connection
        let text: String
    }

    var body: some View {
        let blocks = answer.components(separatedBy: String(repeating: "\u{60}", count: 3))
        VStack(alignment: .leading, spacing: 12) {
            ForEach(blocks.indices, id: \.self) { i in
                let block = blocks[i]
                if i % 2 == 0 {
                    MarkdownBody(source: block)
                        .environment(\.openURL, OpenURLAction { url in
                            ["http", "https"].contains(url.scheme?.lowercased() ?? "") ? .systemAction : .discarded
                        })
                } else {
                    code(block, complete: i < blocks.count - 1)
                }
            }
        }
        .alert("确认填入终端？", isPresented: showing($proposal), presenting: proposal) { command in
            Button("填入，不回车") {
                guard model.chatSession === command.session, model.chat === chat,
                      command.session.connection === command.link, command.session.state == .online else {
                    chat.problem = "会话已变化，请重新选择。"
                    return
                }
                model.selection = command.session.id
                model.dismissChat()
                model.tab = .terminal
                command.session.pasteConfirmed(command.text)
            }
            Button("取消", role: .cancel) {}
        } message: { command in
            Text(verbatim: "\(command.session.host.name)  \(command.session.host.endpoint)\n\n\(command.text)\n\n请先确认终端处于空白命令提示符。")
        }
    }

    private func code(_ block: String, complete: Bool) -> some View {
        let rows = block.components(separatedBy: "\n")
        let language = rows.count > 1 ? (rows.first ?? "").lowercased() : ""
        let body = (rows.count > 1 ? rows.dropFirst().joined(separator: "\n") : block)
            .trimmingCharacters(in: .newlines)
        return VStack(alignment: .leading) {
            HStack {
                Text(verbatim: language).lineLimit(1).foregroundStyle(.secondary)
                Spacer()
                Button("复制") { UIPasteboard.general.string = body }
                if complete, ["sh", "bash", "zsh", "shell"].contains(language), !body.isEmpty,
                   body.count < 2048, body.rangeOfCharacter(from: .controlCharacters) == nil,
                   !body.contains(where: \.isNewline), !body.unicodeScalars.contains(where: { $0.properties.generalCategory == .format }),
                   let session = model.chatSession, let link = session.connection {
                    Button("填入终端") { proposal = Proposal(session: session, link: link, text: body) }
                }
            }.font(.caption)
            ScrollView(.horizontal) { Text(verbatim: body).font(.callout.monospaced()).textSelection(.enabled) }
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// Preserve soft line breaks in terminal transcripts, with block styling for headings and lists.
struct MarkdownBody: View {
    let source: String

    private var formatted: AttributedString {
        var result = AttributedString()
        let lines = source.trimmingCharacters(in: .newlines).components(separatedBy: .newlines)
        for (number, line) in lines.enumerated() {
            if number != 0 { result += AttributedString("\n") }
            var value = line
            let marks = value.prefix(while: { $0 == "#" }).count
            let heading = (1...6).contains(marks) && value.dropFirst(marks).first == " "
            if heading { value = String(value.dropFirst(marks + 1)) }
            if value.hasPrefix("- ") || value.hasPrefix("* ") { value = "•  " + value.dropFirst(2) }
            var text = (try? AttributedString(markdown: value, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(value)
            if heading { text.font = marks <= 2 ? Font.title3.bold() : Font.headline }
            result += text
        }
        return result
    }
    var body: some View {
        Text(formatted).textSelection(.enabled).lineSpacing(4)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
