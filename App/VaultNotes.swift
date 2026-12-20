import SwiftUI
import NetcattyCore

private extension VaultNote {
    var displayTitle: String {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty { return name }
        let first = content.prefix(120).split(whereSeparator: \.isNewline).first
        return first.map(String.init) ?? "无标题笔记"
    }

    static var now: Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

private extension Profile {
    var noteHostID: String { sourceID ?? id.uuidString }
}

// Desktop note paths include all ancestors. Keep the saved order independent of list sorting.
private enum NoteFolders {
    static func clean(_ path: String) -> String {
        path.split(separator: "/").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "/")
    }

    static func contains(_ group: String, _ path: String) -> Bool {
        let path = clean(path)
        return path == group || (!group.isEmpty && path.hasPrefix(group + "/"))
    }

    static func ancestors(_ path: String) -> [String] {
        var prefix = ""
        return clean(path).split(separator: "/").map { part in
            prefix += (prefix.isEmpty ? "" : "/") + part
            return prefix
        }
    }

    static func adding(_ path: String, to saved: [String]) -> [String] {
        var seen = Set(saved.map(clean))
        return saved + ancestors(path).filter { seen.insert($0).inserted }
    }

    static func all(_ shelf: Shelf) -> [String] {
        let names = Set(shelf.noteGroups + shelf.notes.map(\.group))
        return Set(names.flatMap(ancestors)).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func move(_ source: String, to destination: String?, in shelf: inout Shelf) {
        func replace(_ path: String) -> String? {
            guard contains(source, path) else { return path }
            return destination.map { $0 + clean(path).dropFirst(source.count) }
        }
        var seen = Set<String>()
        shelf.noteGroups = shelf.noteGroups.compactMap(replace).filter { seen.insert($0).inserted }
        let now = VaultNote.now
        var notes = shelf.notes
        for index in notes.indices where contains(source, notes[index].group) {
            notes[index].group = replace(notes[index].group) ?? ""
            notes[index].updatedAt = now
        }
        shelf.notes = notes
    }
}

private struct NoteDraft: Identifiable {
    let original: VaultNote?
    var item: VaultNote
    var id: String { item.id }

    init(_ note: VaultNote? = nil, group: String? = nil, tag: String? = nil) {
        original = note
        item = note ?? VaultNote()
        if let group { item.group = group }
        if let tag { item.tags = [tag] }
    }
}

struct VaultNotes: View {
    @Environment(Workspace.self) private var model
    @State private var query = ""
    @State private var group: String?
    @State private var tag: String?
    @State private var editing: NoteDraft?
    @State private var deleting: VaultNote?
    @State private var issue: String?

    private var tags: [String] { Set(model.shelf.notes.flatMap(\.tags)).sorted() }
    private var folders: [String] { NoteFolders.all(model.shelf) }

    private var matches: [VaultNote] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let hosts: Set<String> = term.isEmpty ? [] : Set(model.profiles.lazy.filter {
            $0.host.name.localizedCaseInsensitiveContains(term) || $0.host.address.localizedCaseInsensitiveContains(term)
        }.map(\.noteHostID))
        return model.shelf.notes.filter { note in
            if let group, !NoteFolders.contains(group, note.group) { return false }
            if let tag, !note.tags.contains(tag) { return false }
            return term.isEmpty || note.title.localizedCaseInsensitiveContains(term) ||
                note.group.localizedCaseInsensitiveContains(term) || note.tags.contains { $0.localizedCaseInsensitiveContains(term) } ||
                !hosts.isDisjoint(with: note.linkedHostIds) || note.content.localizedCaseInsensitiveContains(term)
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    var body: some View {
        let notes = matches
        VStack(spacing: 0) {
            HStack {
                SearchBox(text: $query, prompt: "搜索标题、正文、标签或主机")
                filters
            }.padding(.horizontal, 16).padding(.vertical, 10)
            if group != nil || tag != nil {
                HStack {
                    if let group { Button { self.group = nil } label: { Label(group.isEmpty ? "未分组" : group, systemImage: "xmark") } }
                    if let tag { Button { self.tag = nil } label: { Label("#" + tag, systemImage: "xmark") } }
                    Spacer(minLength: 0)
                }.buttonStyle(.bordered).font(.caption).lineLimit(1).padding(.horizontal, 16).padding(.bottom, 8)
            }
            if notes.isEmpty {
                if model.shelf.notes.isEmpty {
                    ContentUnavailableView {
                        Label("还没有笔记", systemImage: "note.text")
                    } description: {
                        Text("用 Markdown 记录维护步骤，也可以关联保险库中的主机。")
                    } actions: {
                        Button("新建笔记", action: add).buttonStyle(.borderedProminent)
                    }
                } else {
                    ContentUnavailableView {
                        Label("没有匹配的笔记", systemImage: "magnifyingglass")
                    } actions: {
                        Button("查看全部") { group = nil; tag = nil; query = "" }
                    }
                }
            } else {
                List {
                    if notes.contains(where: \.isPinned) {
                        Section("置顶") { ForEach(notes.filter(\.isPinned)) { row($0) } }
                    }
                    if notes.contains(where: { !$0.isPinned }) {
                        Section("最近更新") { ForEach(notes.filter { !$0.isPinned }) { row($0) } }
                    }
                }.contentMargins(.top, 0, for: .scrollContent).scrollDismissesKeyboard(.interactively)
            }
        }
        .navigationTitle("笔记").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                NavigationLink { NoteFolderManager() } label: { Image(systemName: "folder.badge.gearshape") }
                    .accessibilityLabel("管理笔记分组")
                Button("新建笔记", systemImage: "square.and.pencil", action: add)
                    .accessibilityIdentifier("notes.add")
            }
        }
        .onChange(of: folders) { if let group, !group.isEmpty, !folders.contains(group) { self.group = nil } }
        .onChange(of: tags) { if let tag, !tags.contains(tag) { self.tag = nil } }
        .sheet(item: $editing) { NoteEditor(draft: $0) }
        .alert("删除笔记？", isPresented: showing($deleting), presenting: deleting) { note in
            Button("删除", role: .destructive) { change(note, deleting: true) }
            Button("取消", role: .cancel) {}
        } message: { note in Text(verbatim: note.displayTitle) }
        .alert("笔记未更新", isPresented: showing($issue)) { Button("好") {} } message: { Text(issue ?? "") }
    }

    private var filters: some View {
        Menu {
            Picker("分组", selection: $group) {
                Text("全部分组").tag(String?.none)
                Text("未分组").tag(String?.some(""))
                ForEach(folders, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
            }.pickerStyle(.menu)
            if !tags.isEmpty {
                Picker("标签", selection: $tag) {
                    Text("全部标签").tag(String?.none)
                    ForEach(tags, id: \.self) { Text(verbatim: $0).tag(Optional($0)) }
                }.pickerStyle(.menu)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle").font(.title2).frame(width: 44, height: 44)
        }.accessibilityLabel("筛选分组和标签")
    }

    private func row(_ note: VaultNote) -> some View {
        Button { editing = NoteDraft(note) } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    if note.isPinned { Image(systemName: "pin.fill").foregroundStyle(Color.clay).font(.caption) }
                    Text(verbatim: note.displayTitle).font(.headline).lineLimit(2)
                    Spacer(minLength: 4)
                    if note.updatedAt > 0 {
                        Text(Date(timeIntervalSince1970: Double(note.updatedAt) / 1000), style: .date)
                            .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                if !note.content.isEmpty {
                    Text(verbatim: String(note.content.prefix(240))).font(.subheadline)
                        .foregroundStyle(.secondary).lineLimit(2)
                }
                if !note.group.isEmpty || !note.tags.isEmpty || !note.linkedHostIds.isEmpty {
                    HStack {
                        if !note.group.isEmpty { Label(note.group, systemImage: "folder") }
                        if !note.tags.isEmpty { Text(verbatim: "#" + note.tags.joined(separator: "  #")) }
                        if !note.linkedHostIds.isEmpty {
                            Label(String(note.linkedHostIds.count), systemImage: "server.rack")
                        }
                    }.lineLimit(1).font(.caption).foregroundStyle(Color.clay)
                }
            }.padding(.vertical, 4).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            pinButton(note)
            Button("删除", systemImage: "trash", role: .destructive) { deleting = note }
        }
        .swipeActions(edge: .leading) { pinButton(note).tint(.orange) }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("删除", systemImage: "trash", role: .destructive) { deleting = note }
        }
    }

    private func pinButton(_ note: VaultNote) -> some View {
        Button(note.isPinned ? "取消置顶" : "置顶", systemImage: note.isPinned ? "pin.slash" : "pin") {
            change(note, deleting: false)
        }
    }

    private func add() { editing = NoteDraft(group: group, tag: tag) }

    private func change(_ note: VaultNote, deleting: Bool) {
        var shelf = model.shelf
        guard let index = shelf.notes.firstIndex(where: { $0.id == note.id }), shelf.notes[index] == note,
              shelf.notes.lastIndex(where: { $0.id == note.id }) == index else {
            issue = "笔记已更改，请重新选择。"
            return
        }
        if deleting { shelf.notes.remove(at: index) }
        else {
            shelf.notes[index].isPinned.toggle()
            shelf.notes[index].updatedAt = VaultNote.now
        }
        do { try model.commit(shelf) } catch { issue = error.localizedDescription }
    }
}

private struct NoteEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    let draft: NoteDraft
    @State private var item: VaultNote
    @State private var preview: Bool
    @State private var newTags = ""
    @State private var issue: String?
    @State private var conflict = false
    @State private var discard = false

    init(draft: NoteDraft) {
        self.draft = draft
        _item = State(initialValue: draft.item)
        _preview = State(initialValue: draft.original != nil)
    }

    private var dirty: Bool { item != draft.item || !newTags.isEmpty }
    private var canSave: Bool {
        (draft.original == nil || dirty) &&
        (!item.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
         !item.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker("笔记视图", selection: $preview) {
                    Text("编辑").tag(false)
                    Text("预览").tag(true)
                }.pickerStyle(.segmented).padding(.horizontal).padding(.vertical, 8)
                if preview { reading } else { writing }
            }
            .navigationTitle(draft.original == nil ? "新建笔记" : "笔记详情")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(dirty ? "取消" : "关闭") {
                        if dirty { discard = true } else { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") { save() }.disabled(!canSave).accessibilityIdentifier("notes.save")
                }
            }
            .interactiveDismissDisabled(dirty)
            .alert("放弃未保存的更改？", isPresented: $discard) {
                Button("放弃", role: .destructive) { dismiss() }
                Button("继续编辑", role: .cancel) {}
            }
            .alert("这条笔记已在其他位置修改或删除", isPresented: $conflict) {
                Button("另存为新笔记") { save(copy: true) }
                Button("保留草稿", role: .cancel) {}
            } message: { Text("另存时会保留最新版本，不会覆盖其他设备的更改。") }
            .alert("未能保存", isPresented: showing($issue)) { Button("好") {} } message: { Text(issue ?? "") }
        }
    }

    private var reading: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !item.title.isEmpty { Text(verbatim: item.title).font(.title2.bold()).textSelection(.enabled) }
                if !item.group.isEmpty { Label(item.group, systemImage: "folder").foregroundStyle(.secondary) }
                if !item.tags.isEmpty {
                    Text(verbatim: "#" + item.tags.joined(separator: "  #")).font(.subheadline).foregroundStyle(Color.clay)
                }
                if !item.linkedHostIds.isEmpty {
                    let names = model.profiles.filter { item.linkedHostIds.contains($0.noteHostID) }.map(\.host.name)
                    Label(names.isEmpty ? "关联主机不在本机" : names.joined(separator: "、"), systemImage: "server.rack")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                if !item.content.isEmpty { MarkdownBody(source: item.content) }
                else { Text("暂无正文").foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding()
        }.onAppear { appendTags() }
    }

    private var writing: some View {
        Form {
            Section {
                TextField("标题", text: $item.title, axis: .vertical).font(.headline)
                TextEditor(text: $item.content).font(.body.monospaced()).frame(minHeight: 225)
                    .accessibilityLabel("Markdown 正文")
            }
            Section {
                Toggle("置顶", isOn: $item.isPinned)
                HStack {
                    TextField("分组，例如 运维/数据库", text: $item.group)
                    Menu {
                        Button("未分组") { item.group = "" }
                        ForEach(NoteFolders.all(model.shelf), id: \.self) { name in
                            Button(name) { item.group = name }
                        }
                    } label: { Image(systemName: "folder").frame(width: 44, height: 44) }
                        .accessibilityLabel("选择笔记分组")
                }
                NavigationLink {
                    NoteHostPicker(ids: $item.linkedHostIds)
                } label: {
                    LabeledContent("关联主机", value: "\(item.linkedHostIds.count) 台")
                }
            }
            Section("标签") {
                HStack {
                    TextField("添加标签，用逗号分隔", text: $newTags).onSubmit(appendTags)
                    Button("添加", action: appendTags).buttonStyle(.borderless).disabled(newTags.isEmpty)
                }
                ForEach(Array(item.tags.enumerated()), id: \.offset) { index, tag in
                    HStack {
                        Text(verbatim: tag)
                        Spacer()
                        Button("移除标签", systemImage: "minus.circle") { item.tags.remove(at: index) }
                            .labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                }
            }
        }.autocorrectionDisabled().textInputAutocapitalization(.never).scrollDismissesKeyboard(.interactively)
    }

    private func appendTags() {
        for part in newTags.split(whereSeparator: { $0 == "," || $0 == "，" }) {
            let tag = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tag.isEmpty, !item.tags.contains(tag) { item.tags.append(tag) }
        }
        newTags = ""
    }

    private func save(copy: Bool = false) {
        appendTags()
        var shelf = model.shelf
        var updated = item
        if updated.title != draft.item.title { updated.title = updated.title.trimmingCharacters(in: .whitespacesAndNewlines) }
        if draft.original == nil || item.group != draft.item.group || copy {
            updated.group = NoteFolders.clean(item.group)
            shelf.noteGroups = NoteFolders.adding(updated.group, to: shelf.noteGroups)
        }
        updated.updatedAt = VaultNote.now
        if let original = draft.original, !copy {
            guard let index = shelf.notes.firstIndex(where: { $0.id == original.id }), shelf.notes[index] == original,
                  shelf.notes.lastIndex(where: { $0.id == original.id }) == index else { conflict = true; return }
            shelf.notes[index] = updated
        } else {
            updated.id = UUID().uuidString
            updated.createdAt = updated.updatedAt
            shelf.notes.insert(updated, at: 0)
        }
        do { try model.commit(shelf); dismiss() } catch { issue = error.localizedDescription }
    }
}

private struct NoteHostPicker: View {
    @Environment(Workspace.self) private var model
    @Binding var ids: [String]
    @State private var query = ""

    var body: some View {
        let known = Set(model.profiles.map(\.noteHostID))
        let missing = ids.filter { !known.contains($0) }
        List {
            Section {
                ForEach(model.profiles.filter { p in
                    query.isEmpty || [p.host.name, p.host.address, p.group].contains { $0.localizedCaseInsensitiveContains(query) }
                }) { p in
                    Button {
                        if ids.contains(p.noteHostID) { ids.removeAll { $0 == p.noteHostID } }
                        else { ids.append(p.noteHostID) }
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(verbatim: p.host.name)
                                Text(verbatim: p.host.endpoint).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if ids.contains(p.noteHostID) { Image(systemName: "checkmark").foregroundStyle(Color.clay) }
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(ids.contains(p.noteHostID) ? .isSelected : [])
                }
            }
            if !missing.isEmpty {
                Section {
                    ForEach(Array(Set(missing)).sorted(), id: \.self) { id in
                        HStack {
                            Text(verbatim: id).font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("解除") { ids.removeAll { $0 == id } }.buttonStyle(.borderless)
                        }
                    }
                } header: { Text("本机未找到的主机") } footer: { Text("保留关联，其他设备仍可使用。") }
            }
        }
        .overlay { if known.isEmpty && missing.isEmpty { ContentUnavailableView("还没有主机", systemImage: "server.rack") } }
        .navigationTitle("关联主机").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索主机名、地址或分组")
    }
}

private struct NoteFolderManager: View {
    private struct Selection: Equatable {
        let path: String
        let groups: [String]
        let notes: [VaultNote]

        init(_ path: String, shelf: Shelf) {
            self.path = path
            groups = shelf.noteGroups.filter { NoteFolders.contains(path, $0) }
            notes = shelf.notes.filter { NoteFolders.contains(path, $0.group) }
        }
    }

    @Environment(Workspace.self) private var model
    @State private var name = ""
    @State private var editing: Selection?
    @State private var removing: Selection?
    @State private var issue: String?

    var body: some View {
        Form {
            Section {
                TextField("分组路径", text: $name).autocorrectionDisabled().textInputAutocapitalization(.never)
                Button("保存") { apply(editing, destination: NoteFolders.clean(name)) }
                    .disabled(NoteFolders.clean(name).isEmpty || NoteFolders.clean(name) == editing?.path)
                if editing != nil { Button("取消重命名") { editing = nil; name = "" } }
            } header: {
                Text(editing.map { "重命名「\($0.path)」" } ?? "新增分组")
            } footer: {
                Text("用 / 分隔层级，例如「工作/数据库」。重命名会同时更新子分组和笔记。")
            }
            Section("笔记分组") {
                ForEach(NoteFolders.all(model.shelf), id: \.self) { path in
                    Button {
                        name = path
                        editing = Selection(path, shelf: model.shelf)
                    } label: {
                        Label(path, systemImage: "folder").foregroundStyle(Color.primary)
                    }.swipeActions(allowsFullSwipe: false) {
                        Button("移除", role: .destructive) { removing = Selection(path, shelf: model.shelf) }
                    }
                }
            }
        }
        .navigationTitle("管理笔记分组").navigationBarTitleDisplayMode(.inline)
        .alert("移除分组及其子分组？", isPresented: showing($removing), presenting: removing) { selection in
            Button("移除分组", role: .destructive) { apply(selection, destination: nil) }
            Button("取消", role: .cancel) {}
        } message: { selection in
            Text("「\(selection.path)」下的 \(selection.notes.count) 条笔记会移至未分组，正文和关联主机保留。")
        }
        .alert("分组未更新", isPresented: showing($issue)) { Button("好") {} } message: { Text(issue ?? "") }
    }

    private func apply(_ old: Selection?, destination: String?) {
        var shelf = model.shelf
        if let destination, NoteFolders.all(shelf).contains(destination) {
            issue = "已有同名分组，请使用其他名称。"
            return
        }
        if let old {
            guard old == Selection(old.path, shelf: shelf) else {
                issue = "分组或笔记已更改，请重新选择分组。"
                return
            }
            if let destination, NoteFolders.contains(old.path, destination) {
                issue = "无法将分组移到自己的子分组中。"
                return
            }
            NoteFolders.move(old.path, to: destination, in: &shelf)
        }
        if let destination { shelf.noteGroups = NoteFolders.adding(destination, to: shelf.noteGroups) }
        do {
            try model.commit(shelf)
            editing = nil
            name = ""
        } catch { issue = error.localizedDescription }
    }
}
