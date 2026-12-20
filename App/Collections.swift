import SwiftUI
import NetcattyCore
import UniformTypeIdentifiers
import class SwiftTerm.TerminalView

struct SnippetsView: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    var onConnect: (() -> Void)? = nil
    @State private var query = ""
    @State private var edit: Snippet?
    @State private var remove: Snippet?
    @State private var run: SnippetTarget?
    @State private var error = false
    private struct SnippetTarget: Identifiable {
        let id = UUID()
        let item: Snippet
        let session: Session
        let generation: UUID
    }
    private var matches: [Snippet] {
        model.shelf.snippets.filter { s in
            query.isEmpty || [s.name, s.command, s.group].joined(separator: " ").localizedCaseInsensitiveContains(query)
        }
    }
    private var sections: [String: [Snippet]] { Dictionary(grouping: matches, by: \.group) }

    private func connect() {
        if let onConnect { onConnect() }
        else { model.switcherPresented = true }
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader("片段") {
                SessionPicker(onConnect: connect)
                Button { edit = Snippet() } label: { Image(systemName: "plus").frame(width: 40, height: 44) }
                    .accessibilityLabel("新建片段")
                if onConnect != nil {
                    Button("完成") { dismiss() }.lineLimit(1).fixedSize(horizontal: true, vertical: false)
                }
            }
            SearchBox(text: $query, prompt: "搜索名称、命令或分组").padding(.horizontal, 16).padding(.vertical, 10)
            if matches.isEmpty {
                EmptyPage(symbol: "chevron.left.forwardslash.chevron.right",
                          title: query.isEmpty ? "还没有命令片段" : "未找到匹配的片段",
                          subtitle: "保存常用命令，连接后再选择要发送到的终端。",
                          primary: "新建片段", action: { edit = Snippet() }, controls: 58)
            } else {
                List {
                    ForEach(sections.keys.sorted(), id: \.self) { name in
                        Section(name.isEmpty ? "常用命令" : name) {
                            ForEach(sections[name] ?? []) { item in row(item) }
                        }
                    }
                }.contentMargins(.top, 0, for: .scrollContent)
                    .scrollDismissesKeyboard(.interactively)
            }
        }
        .sheet(item: $edit) { SnippetEditor(item: $0) }
        .alert("删除此片段？", isPresented: showing($remove), presenting: remove) { item in
            Button("删除", role: .destructive) { model.change { $0.snippets.removeAll { $0.id == item.id } } }
            Button("取消", role: .cancel) {}
        }
        .alert("确认发送到终端", isPresented: showing($run), presenting: run) { target in
            if !target.item.command.contains(where: \.isNewline) {
                Button("仅填入") { send(target, enter: false) }
            }
            Button("发送并回车", role: .destructive) { send(target, enter: true) }
            Button("取消", role: .cancel) {}
        } message: { target in
            Text(verbatim: target.session.host.name + " · " + target.session.host.endpoint + "\n\n" + target.item.command)
        }
        .alert("目标连接已变更，请重新选择", isPresented: $error) { Button("好") {} }
    }

    private func row(_ item: Snippet) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(item.name).font(.headline)
                Spacer()
                Menu {
                    Button("编辑", systemImage: "pencil") { edit = item }
                    Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = item.command }
                    Button("删除", systemImage: "trash", role: .destructive) { remove = item }
                } label: { Image(systemName: "ellipsis.circle").frame(width: 34, height: 32) }
            }
            Text(verbatim: item.command).font(.callout.monospaced()).lineLimit(5).textSelection(.enabled)
            HStack {
                Spacer()
                if let s = model.active, s.state == .online {
                    Button {
                        run = SnippetTarget(item: item, session: s, generation: s.generation)
                    } label: {
                        Label("发送到 \(s.host.name)", systemImage: "paperplane")
                            .lineLimit(2).truncationMode(.middle)
                    }.buttonStyle(.bordered)
                        .disabled(item.command.unicodeScalars.contains {
                            CharacterSet.controlCharacters.contains($0) && $0.value != 10 && $0.value != 13
                        })
                } else {
                    Button("选择主机", action: connect).buttonStyle(.bordered)
                }
            }
        }.padding(.vertical, 4)
    }

    private func send(_ target: SnippetTarget, enter: Bool) {
        let s = target.session
        guard s.state == .online, s.generation == target.generation, model.active === s,
              !model.chatPresented, model.tab == (onConnect == nil ? .snippets : .terminal) else {
            error = true
            return
        }
        s.pasteConfirmed(target.item.command, enter: enter)
        if onConnect != nil { dismiss() }
        else { model.tab = .terminal }
    }
}

struct SnippetEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var item: Snippet
    @State private var original: Snippet?
    @State private var issue: String?
    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $item.name)
                TextField("分组（可选）", text: $item.group)
                Section("命令") {
                    TextEditor(text: $item.command).font(.body.monospaced()).frame(minHeight: 175)
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .onAppear { original = model.shelf.snippets.first { $0.id == item.id } }
            .navigationTitle("命令片段").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var next = model.shelf
                        guard next.snippets.first(where: { $0.id == item.id }) == original else {
                            issue = "片段已更改，请重新打开。"
                            return
                        }
                        next.snippets.removeAll { $0.id == item.id }
                        next.snippets.insert(item, at: 0)
                        do { try model.commit(next); dismiss() } catch { issue = error.localizedDescription }
                    }.disabled(item.name.isEmpty || item.command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}

struct KeyRingView: View {
    @Environment(Workspace.self) private var model
    @State private var edit: IdentityFile?
    @State private var deleting: IdentityFile?
    @State private var issue: String?
    var body: some View {
        List {
            Section {
                Button("新增 SSH 密钥", systemImage: "plus") { edit = IdentityFile() }
                ForEach(model.shelf.keys) { key in
                    let count = model.profiles.filter { $0.host.identityID == key.id }.count
                    Button {
                        edit = key
                    } label: {
                        LabeledContent(key.name, value: "\(count) 台主机").foregroundStyle(Color.primary)
                    }.swipeActions {
                        Button("删除", role: .destructive) { deleting = key }.disabled(count > 0)
                    }
                }
            } footer: { Text("保存后可在多台主机中复用。删除密钥前，请先解除所有主机关联。") }
            if let issue { Text(issue).foregroundStyle(.red) }
        }
        .navigationTitle("SSH 密钥").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $edit) { IdentityEditor(key: $0) }
        .alert("从钥匙串移除此密钥？", isPresented: showing($deleting), presenting: deleting) { key in
            Button("移除", role: .destructive) {
                guard !model.profiles.contains(where: { $0.host.identityID == key.id }) else { return }
                var next = model.shelf
                next.keys.removeAll { $0.id == key.id }
                do { try model.commit(next) } catch { issue = error.localizedDescription }
            }
            Button("取消", role: .cancel) {}
        }
    }
}

private struct IdentityEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var key: IdentityFile
    @State private var original: IdentityFile?
    @State private var issue: String?
    @State private var reading = false
    @State private var reveal = false

    private func recognized(_ text: String) -> Bool {
        ["OPENSSH PRIVATE KEY", "EC PRIVATE KEY", "PRIVATE KEY"].contains { text.contains("-----BEGIN " + $0 + "-----") }
    }

    var body: some View {
        NavigationStack {
            Form {
                TextField("密钥名称", text: $key.name)
                Button("从文件导入", systemImage: "doc.badge.plus") { reading = true }
                Section("OpenSSH Ed25519 或 ECDSA PEM") {
                    if reveal || key.credential.secret.isEmpty {
                        TextEditor(text: $key.credential.secret)
                            .font(.caption.monospaced()).frame(minHeight: 155).onAppear { reveal = true }
                    }
                    Button(reveal ? "隐藏私钥" : "查看并编辑私钥") { reveal.toggle() }
                    SecureField("私钥口令（如有）", text: $key.credential.passphrase)
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }.onAppear { original = model.shelf.keys.first { $0.id == key.id } }
            .navigationTitle("密钥详情").navigationBarTitleDisplayMode(.inline)
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var next = model.shelf
                        guard next.keys.first(where: { $0.id == key.id }) == original else {
                            issue = "密钥资料已更改，请重新打开。"
                            return
                        }
                        next.keys.removeAll { $0.id == key.id }
                        next.keys.insert(key, at: 0)
                        do { try model.commit(next); dismiss() } catch { issue = error.localizedDescription }
                    }.disabled(key.name.isEmpty || !recognized(key.credential.secret))
                }
            }
            .fileImporter(isPresented: $reading, allowedContentTypes: [.data]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    let file = try FileHandle(forReadingFrom: url)
                    defer { try? file.close() }
                    let data = try file.read(upToCount: 131073) ?? Data()
                    guard data.count <= 131072, let keyText = String(data: data, encoding: .utf8),
                          recognized(keyText) else { throw SSHFailure.invalidKey }
                    if key.name.isEmpty { key.name = url.lastPathComponent }
                    key.credential.secret = keyText
                    key.credential.passphrase = ""
                    reveal = false
                } catch { issue = "请选择 OpenSSH Ed25519 或未加密的 ECDSA PEM 私钥。" }
            }
        }
    }
}

struct GroupManager: View {
    @Environment(Workspace.self) private var model
    @State private var name = ""
    @State private var old: String?
    private var newName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var index: HostFolders { HostFolders(groups: model.shelf.groups, profiles: model.profiles) }
    private var valid: Bool {
        if let old { return !model.shelf.hasDesktopDefaults(old) && model.shelf.canMoveGroup(old, to: newName) }
        return HostFolders.valid(newName) && !index.paths.contains(newName)
    }
    var body: some View {
        Form {
            Section(old.map { "重命名「\($0)」" } ?? "新增分组") {
                TextField("分组名称，例如 生产/上海", text: $name)
                Button("保存") {
                    model.change { shelf in
                        if let old {
                            shelf.moveGroup(old, to: newName)
                        } else { shelf.groups.append(newName) }
                    }
                    old = nil
                    name = ""
                }.disabled(!valid)
                if old != nil { Button("取消重命名") { old = nil; name = "" } }
            }
            Section("已保存的分组") {
                ForEach(index.paths, id: \.self) { group in
                    if model.shelf.hasDesktopDefaults(group) {
                        Label(group, systemImage: "lock").foregroundStyle(.secondary)
                    } else {
                    Button(group) { name = group; old = group }.swipeActions {
                        if model.shelf.groups.contains(group) {
                        Button("移除", role: .destructive) {
                            model.change { shelf in
                                shelf.groups.removeAll { $0 == group }
                                for index in shelf.profiles.indices where shelf.profiles[index].group == group {
                                    shelf.profiles[index].group = ""
                                }
                            }
                            if old == group { old = nil; name = "" }
                        }
                        }
                    }
                    }
                }
            }
            Text("用 / 建立子分组，重命名会同步移动子分组。移除分组时只将直属主机移到根目录。带锁的分组包含桌面版继承设置，请在桌面版修改。").font(.footnote).foregroundStyle(.secondary)
        }.navigationTitle("管理分组").navigationBarTitleDisplayMode(.inline)
    }
}
