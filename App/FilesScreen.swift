import SwiftUI
import NetcattyCore
import UniformTypeIdentifiers

struct FilesScreen: View {
    @Environment(Workspace.self) private var model
    @AppStorage("files.two") private var dual = false
    @AppStorage("files.rows") private var rows = false
    @State private var left = BrowserPane()
    @State private var right = BrowserPane()
    @State private var initialized = false
    @State private var followedGeneration: UUID?

    private var sources: [Session] { model.sessions.filter { $0.state == .online && $0.connection != nil } }
    private var source: Session? { sources.first { $0.id == model.selection } }
    private var busy: Bool { left.job != nil || right.job != nil }

    // Keep a manually chosen folder until the active shell changes. A transfer
    // must finish before its pane can follow the latest selection.
    private func followSelection() {
        guard model.tab == .files else { return }
        let selected = source
        if !initialized {
            initialized = true
            right.select(nil)
            left.select(selected)
        } else {
            guard !busy, selected?.generation != followedGeneration || selected?.requestedFiles == true else { return }
            if let selected, left.directory.link !== selected.connection { left.select(selected) }
        }
        selected?.requestedFiles = false
        followedGeneration = selected?.generation
    }

    var body: some View {
        VStack(spacing: 0) {
            PageHeader("文件") {
                ChatButton()
                Button { dual.toggle() } label: {
                    Image(systemName: dual ? "rectangle" : "rectangle.split.2x1").frame(width: 35, height: 44)
                }.accessibilityLabel(dual ? "切换单栏" : "切换双栏").disabled(busy)
                if dual {
                    Button { rows.toggle() } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                        .accessibilityLabel("切换分栏方向")
                }
                Button { model.switcherPresented = true } label: { Image(systemName: "server.rack").frame(width: 36, height: 44) }
                    .accessibilityLabel("连接服务器")
            }
            let layout = rows ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            layout {
                Browser(pane: left, other: dual ? right : nil, sources: sources)
                if dual {
                    Divider()
                    Browser(pane: right, other: left, sources: sources)
                }
            }
        }
        .onChange(of: model.tab, initial: true) { followSelection() }
        .onChange(of: source?.generation) { followSelection() }
        .onChange(of: busy) { _, running in if !running { followSelection() } }
        .onChange(of: sources.compactMap { $0.connection.map(ObjectIdentifier.init) }) {
            for pane in [left, right] {
                if let link = pane.directory.link, (pane.ready || pane.job != nil),
                   !sources.contains(where: { $0.connection === link }) {
                    pane.disconnected()
                }
            }
        }
    }
}

private struct EditDocument: Identifiable {
    let id = UUID()
    let directory: FileDirectory
    var name: String
    var body: String
    var original: String?
    var bytes: Data?
    var mode: UInt32?
}
private struct Export: Identifiable {
    let id = UUID()
    let url: URL
}

@Observable @MainActor private final class BrowserPane {
    var directory = FileDirectory(link: nil, title: "本机", path: "/")
    var ready = false
    var files = [RemoteItem]()
    var job: Task<Void, Never>?
    var issue: String?
    var search = ""
    var progress: Double?
    var status = ""
    var document: EditDocument?
    var export: Export?
    var staging: URL?
    private var remembered = [UUID: String]()
    private var selected: UUID?
    private var phone = "/"
    private var token = UUID()
    private var last = Date.distantPast
    private var started = Date()
    private var previous: UInt64 = 0

    func select(_ session: Session?) {
        guard job == nil else { return }
        if ready {
            if let selected { remembered[selected] = directory.path } else { phone = directory.path }
        }
        ready = false
        selected = session?.id
        search = ""
        files = []
        if let session, let link = session.connection {
            directory = FileDirectory(link: link, title: session.host.name, path: remembered[session.id] ?? ".")
        } else { directory = FileDirectory(link: nil, title: "本机", path: phone) }
        browse(directory.path)
    }

    func disconnected() {
        token = UUID()
        job?.cancel()
        job = nil
        ready = false
        files = []
        issue = "SFTP 连接已断开，请重新选择文件来源。"
    }

    func browse(_ path: String) {
        let dest = directory.moving(to: path)
        perform("读取目录") { _ in try await self.refresh(dest) }
    }

    func refresh(_ dest: FileDirectory) async throws {
        let (dir, newFiles) = try await dest.listing()
        try Task.checkCancellation()
        if directory.path != dir.path { search = "" }
        directory = dir
        files = newFiles
        ready = true
    }

    func perform(_ title: String, _ action: @escaping @MainActor (@escaping FileProgress) async throws -> Void) {
        guard job == nil else { return }
        token = UUID()
        let id = token
        status = title
        started = Date()
        last = .distantPast
        previous = 0
        progress = nil
        let callback: FileProgress = { [weak self] done, total in
            await self?.report(id, done, total)
        }
        job = Task { @MainActor in
            defer { if self.token == id { self.job = nil } }
            do { try await action(callback) }
            catch {
                guard self.token == id, !Task.isCancelled else { return }
                self.issue = (error as? FileFailure)?.localizedDescription ?? "操作未完成，请检查目录、访问权限、可用空间和 SFTP 连接。"
            }
        }
    }

    private func report(_ id: UUID, _ done: UInt64, _ total: UInt64?) {
        guard id == token else { return }
        let now = Date()
        if done < previous { started = now }
        guard now.timeIntervalSince(last) >= 0.15 || done == total else { return }
        last = now
        previous = done
        progress = total.flatMap { $0 > 0 ? min(1, Double(done) / Double($0)) : nil }
        let speed = Double(done) / max(0.1, now.timeIntervalSince(started))
        let percent = progress.map { "\(Int($0 * 100))% " } ?? ""
        let expected = total.map { "/" + fileSize($0) } ?? ""
        status = percent + fileSize(done) + expected + " · " + fileSize(UInt64(min(speed, 1e15))) + "/s"
    }

    func open(_ item: RemoteItem, text: Bool) {
        let src = directory
        if item.directory {
            if let path = try? RemotePath.child(item.name, of: src.path) { browse(path) }
            return
        }
        perform("读取文件") { callback in
            let dir = try FileDirectory.temporary()
            defer { if self.staging != dir { try? FileManager.default.removeItem(at: dir) } }
            let file = try await src.stage(item, in: dir, text: text, progress: callback)
            try Task.checkCancellation()
            if text {
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                guard data.count <= 1_048_576, !data.contains(0), let value = String(data: data, encoding: .utf8) else {
                    throw FileFailure.notText
                }
                self.document = EditDocument(directory: src, name: item.name + ".new", body: value, original: item.name, bytes: data, mode: item.regular ? item.mode : nil)
            } else {
                self.staging = dir
                self.export = Export(url: file)
            }
        }
    }
}

private func fileSize(_ count: UInt64) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(clamping: count), countStyle: .file)
}

private struct Browser: View {
    @Bindable var pane: BrowserPane
    let other: BrowserPane?
    let sources: [Session]
    @State private var hidden = false
    @State private var upload = false
    @State private var editing = false
    @State private var selected: RemoteItem?
    @State private var name = ""
    @State private var deleting: RemoteItem?
    @State private var transfer: [RemoteItem]?
    @State private var choosing = false
    @State private var selectedFiles: Set<String> = []
    @State private var permission: RemoteItem?
    @State private var mode = ""
    @State private var target: FileDirectory?
    private var locked: Bool { pane.job != nil || other?.job != nil }
    private var dir: FileDirectory { pane.directory }
    private var visible: [RemoteItem] {
        pane.files.filter { (hidden || !$0.name.hasPrefix(".")) &&
            (pane.search.isEmpty || $0.name.localizedCaseInsensitiveContains(pane.search)) }
    }

    private var listing: some View {
        VStack(spacing: 0) {
            controls.disabled(locked)
            if choosing {
                HStack(spacing: 8) {
                    Button("取消") { finishPicking() }
                    Spacer(minLength: 0)
                    if dir.link == nil {
                        Button("ZIP") { zip(pane.files.filter { selectedFiles.contains($0.name) }) }.disabled(selectedFiles.isEmpty)
                    }
                    Button("复制 \(selectedFiles.count) 项") {
                        target = other?.directory
                        transfer = pane.files.filter { selectedFiles.contains($0.name) }
                    }.disabled(selectedFiles.isEmpty || other?.ready != true)
                }.disabled(locked).font(.footnote.bold()).padding(.horizontal, 9).frame(height: 34)
            }
            if pane.job != nil {
                VStack {
                    if let value = pane.progress { ProgressView(value: value) } else { ProgressView().controlSize(.small) }
                    HStack {
                        Text(pane.status).font(.caption).lineLimit(1).minimumScaleFactor(0.65)
                        Spacer()
                        Button("停止") { pane.job?.cancel() }.font(.caption)
                    }
                }.padding(.horizontal, 8)
            }
            List(visible) { item in row(item).listRowInsets(EdgeInsets(top: 4, leading: 9, bottom: 4, trailing: 5)) }
                .listStyle(.plain).disabled(locked || !pane.ready)
                .overlay {
                    if pane.job == nil && visible.isEmpty {
                        if other == nil && pane.ready && pane.search.isEmpty && pane.files.isEmpty {
                            EmptyPage(symbol: "folder", title: "目录为空", subtitle: "从“文件”App 导入文件，或通过上方菜单切换到 SSH 服务器。",
                                      primary: "导入文件", action: { target = dir; upload = true }, controls: 124)
                        } else {
                            Text(pane.ready ? "目录为空或无匹配项" : "请选择文件来源").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
        .onChange(of: dir.path) { finishPicking() }
        .onChange(of: dir.link.map(ObjectIdentifier.init)) { finishPicking() }
        .onChange(of: other != nil) { finishPicking() }
        .onChange(of: pane.files.map(\.name)) { _, names in selectedFiles.formIntersection(names) }
    }

    private var documents: some View {
        listing
        .fileImporter(isPresented: $upload, allowedContentTypes: [.data], allowsMultipleSelection: true) { result in
            guard let urls = try? result.get(), let dest = target, dest.link === dir.link, dest.path == dir.path, pane.ready else { return }
            pane.perform("导入文件") { progress in
                for url in urls { try await dest.receive(url, progress: progress) }
                try await pane.refresh(dest)
            }
        }
        .sheet(item: $pane.export, onDismiss: {
            if let stage = pane.staging { try? FileManager.default.removeItem(at: stage) }
            pane.staging = nil
        }) { ShareFile(url: $0.url) }
        .sheet(item: $pane.document) { doc in
            FileTextEditor(file: doc) {
                if pane.ready && dir.link === doc.directory.link && dir.path == doc.directory.path { pane.browse(dir.path) }
            }
        }
    }

    var body: some View {
        documents
        .alert(selected == nil ? "新建文件夹" : "重命名", isPresented: $editing) {
            TextField("名称", text: $name).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("确定") {
                let next = name, item = selected, dest = dir
                pane.perform("保存") { _ in
                    try await dest.rename(item, to: next)
                    try await pane.refresh(dest)
                }
            }.disabled(!pane.ready || !RemotePath.valid(name) || pane.files.contains(where: { $0.name == name }))
            Button("取消", role: .cancel) {}
        }
        .alert("修改 Unix 权限", isPresented: showing($permission), presenting: permission) { item in
            TextField("三位八进制数，如 640", text: $mode).keyboardType(.numberPad)
            Button("确认修改") {
                guard let value = UInt32(mode, radix: 8), let link = dir.link else { return }
                let dest = dir
                pane.perform("更新权限") { _ in
                    try await link.setMode(value, item: item, at: dest.path)
                    try await pane.refresh(dest)
                }
            }.disabled(mode.count != 3 || !mode.utf8.allSatisfy { (48...55).contains($0) } || !pane.ready)
            Button("取消", role: .cancel) {}
        } message: { item in Text(verbatim: "\(dir.label)\n\(item.name)\n只修改这一项，不递归更改内容。") }
        .alert("永久删除？", isPresented: showing($deleting), presenting: deleting) { item in
            Button("删除", role: .destructive) {
                let dest = dir
                pane.perform("删除") { _ in
                    try await dest.remove(item)
                    try await pane.refresh(dest)
                }
            }.disabled(!pane.ready)
            Button("取消", role: .cancel) {}
        } message: { item in Text(verbatim: "\(dir.label)\n\(item.name)\n只允许删除文件或空目录。") }
        .alert("复制到另一栏？", isPresented: showing($transfer), presenting: transfer) { item in
            Button("复制") { copy(item) }.disabled(!pane.ready || other?.ready != true)
            Button("取消", role: .cancel) {}
        } message: { items in
            let names = items.prefix(4).map(\.name).joined(separator: "、")
            Text(verbatim: "\(dir.label)\n\(names)（共 \(items.count) 项）\n→ \(target?.label ?? "")\n不覆盖同名文件。目录包含隐藏文件，服务器间传输经本机中转。中断时保留已完成的文件。")
        }
        .alert("文件", isPresented: showing($pane.issue)) { Button("好", role: .cancel) {} }
            message: { Text(pane.issue ?? "") }
    }

    private func finishPicking() {
        choosing = false
        selectedFiles.removeAll()
    }

    private func zip(_ items: [RemoteItem]) {
        guard dir.link == nil, !items.isEmpty, !locked else { return }
        let folder = dir
        let title = items.count == 1 ? items[0].name : "Archive"
        let filename = title + "-\(Int(Date().timeIntervalSince1970)).zip"
        pane.perform("压缩中") { progress in
            try await folder.createZip(items, name: filename, progress: progress)
            finishPicking()
            try await pane.refresh(folder)
        }
    }

    private func copy(_ items: [RemoteItem]) {
        guard let other, let dest = target, dest.link === other.directory.link, dest.path == other.directory.path, !locked else { return }
        let src = dir
        pane.perform("传输中") { progress in
            defer { if other.ready && other.directory.link === dest.link { other.browse(dest.path) } }
            for item in items { try await src.copy(item, to: dest, progress: progress) }
            finishPicking()
        }
    }

    private var controls: some View {
        VStack(spacing: 4) {
            HStack(spacing: 5) {
                Menu {
                    Button("本机 · Netcatty", systemImage: "iphone") { pane.select(nil) }
                    ForEach(sources) { session in
                        Button(session.host.name + " · " + session.host.endpoint) { pane.select(session) }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(verbatim: dir.title).lineLimit(1).truncationMode(.middle)
                        Image(systemName: "chevron.down").font(.caption2)
                    }.frame(minHeight: 36)
                }.font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
                Button { pane.browse(dir.path) } label: { Image(systemName: "arrow.clockwise").frame(width: 30, height: 36) }
                    .accessibilityLabel("刷新")
                Menu {
                    if pane.ready && (dir.link == nil || other?.ready == true) {
                        Button(choosing ? "退出多选" : "多选", systemImage: "checkmark.circle") {
                            if choosing { finishPicking() } else { choosing = true }
                        }
                    }
                    Button("导入文件", systemImage: "arrow.up.doc") { target = dir; upload = true }.disabled(!pane.ready)
                    Button("新建文件夹", systemImage: "folder.badge.plus") {
                        selected = nil
                        name = ""
                        editing = true
                    }.disabled(!pane.ready)
                    Button("新建文本") { pane.document = EditDocument(directory: dir, name: "", body: "") }.disabled(!pane.ready)
                    Button("回到主目录") { pane.browse(dir.link == nil ? "/" : ".") }
                    Toggle("显示隐藏文件", isOn: $hidden)
                } label: { Image(systemName: "plus.circle").frame(width: 30, height: 36) }
            }
            HStack {
                Button { pane.browse(RemotePath.parent(dir.path)) } label: { Image(systemName: "arrow.up").frame(width: 30, height: 30) }
                .accessibilityLabel("上一级").disabled(dir.path == "/" || dir.path == ".")
                Text(verbatim: dir.path).font(.footnote.monospaced()).lineLimit(1).truncationMode(.head)
                Spacer(minLength: 0)
            }
            SearchBox(text: $pane.search, prompt: "搜索")
        }.padding(.horizontal, 9).padding(.vertical, 6)
    }

    private func row(_ item: RemoteItem) -> some View {
        HStack(spacing: 3) {
            Button {
                if choosing {
                    if !selectedFiles.insert(item.name).inserted { selectedFiles.remove(item.name) }
                } else { pane.open(item, text: false) }
            } label: {
                HStack(spacing: 6) {
                    if choosing {
                        Image(systemName: selectedFiles.contains(item.name) ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(Color.clay)
                    } else {
                        Image(systemName: item.directory ? "folder.fill" : "doc").foregroundStyle(Color.clay)
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.name).font(.subheadline).lineLimit(2)
                        if !item.directory, let size = item.size { Text(fileSize(size)).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(choosing && !item.directory && !item.regular)
            Menu {
                if let other, other.ready, item.regular || item.directory {
                    Button("复制到另一栏", systemImage: "doc.on.doc") { target = other.directory; transfer = [item] }
                }
                if dir.link == nil { Button("压缩为 ZIP", systemImage: "archivebox") { zip([item]) } }
                if let current = item.mode, current <= 0o777, item.regular || item.directory {
                    Button("权限 · " + String(format: "%03o", current), systemImage: "key") {
                        mode = String(format: "%03o", current)
                        permission = item
                    }
                }
                if !item.directory {
                    Button("文本编辑与另存", systemImage: "doc.text") { pane.open(item, text: true) }
                    Button("分享", systemImage: "square.and.arrow.up") { pane.open(item, text: false) }
                }
                Button("复制路径") { UIPasteboard.general.string = try? RemotePath.child(item.name, of: dir.path) }
                Button("重命名", systemImage: "pencil") { selected = item; name = item.name; editing = true }
                Button("删除", systemImage: "trash", role: .destructive) { deleting = item }
            } label: { Image(systemName: "ellipsis.circle").frame(width: 34, height: 40) }.disabled(choosing)
        }
    }
}

private struct FileTextEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var file: EditDocument
    let saved: () -> Void
    @State private var busy = false
    @State private var error: String?
    @State private var discard = false
    @State private var replace = false
    @State private var backup: String?
    @State private var font: Double = 15
    private var dirty: Bool { (file.bytes ?? Data()) != Data(file.body.utf8) }

    private func write(_ overwrite: Bool) {
        busy = true
        Task {
            defer { busy = false }
            do {
                if overwrite, let name = file.original, let data = file.bytes {
                    if let link = file.directory.link {
                        guard let mode = file.mode else { throw FileFailure.conflict }
                        backup = try await link.replaceText(name, at: file.directory.path, mode: mode, expected: data, with: file.body)
                        return
                    }
                    try await file.directory.replaceLocal(name, expected: data, with: file.body)
                } else { try await file.directory.save(file.body, as: file.name) }
                saved()
                dismiss()
            } catch { self.error = (error as? FileFailure)?.localizedDescription ?? "写入失败，请检查目录和权限。" }
        }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                Text(file.directory.label).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                TextField("新文件名", text: $file.name).textFieldStyle(.roundedBorder)
                HStack {
                    Stepper("字号 \(Int(font))", value: $font, in: 10...26)
                    if file.original != nil && (file.directory.link == nil || (file.mode ?? UInt32.max) <= 0o777) {
                        Button("保存原件") { replace = true }.disabled(!dirty)
                    }
                }
                FileCodeView(text: $file.body, size: $font)
                Text("UTF-8 · 最大 1 MB · 20 万字符以上暂停高亮").font(.caption).foregroundStyle(.secondary)
            }.padding().autocorrectionDisabled().textInputAutocapitalization(.never).disabled(busy)
                .navigationTitle("编辑文本").navigationBarTitleDisplayMode(.inline)
                .interactiveDismissDisabled()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { if dirty { discard = true } else { dismiss() } }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("另存") { write(false) }.disabled(!RemotePath.valid(file.name) || busy)
                    }
                }
                .alert("放弃未保存的修改？", isPresented: $discard) {
                    Button("放弃修改", role: .destructive) { dismiss() }
                    Button("继续编辑", role: .cancel) {}
                }
                .alert("已保存，旧文件已备份", isPresented: showing($backup), presenting: backup) { path in
                    Button("复制备份路径") { UIPasteboard.general.string = path; saved(); dismiss() }
                    Button("完成") { saved(); dismiss() }
                } message: { path in Text(verbatim: path) }
                .alert(file.directory.link == nil ? "替换本机原件？" : "替换远程原件并保留备份？", isPresented: $replace) {
                    Button("保存原件", role: .destructive) { write(true) }
                    Button("取消", role: .cancel) {}
                } message: { Text(verbatim: file.original ?? "") }
                .alert("写入失败", isPresented: showing($error)) { Button("好") {} } message: { Text(error ?? "") }
        }
    }
}

private struct ShareFile: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
