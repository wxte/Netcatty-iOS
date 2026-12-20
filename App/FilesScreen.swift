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
    @State private var previous: UUID?

    private var sources: [Session] { model.sessions.filter { $0.state == .online && $0.connection != nil } }
    private var busy: Bool { left.job != nil || right.job != nil }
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
                Button { model.tab = .hosts } label: { Image(systemName: "server.rack").frame(width: 34, height: 44) }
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
        .onChange(of: model.tab, initial: true) {
            guard model.tab == .files else { return }
            if !initialized {
                initialized = true
                right.select(nil)
                left.select(sources.first { $0.id == model.selection })
            } else if previous != model.selection, !busy, let source = sources.first(where: { $0.id == model.selection }) {
                left.select(source)
            }
            previous = model.selection
        }
        .onChange(of: sources.compactMap { $0.connection.map(ObjectIdentifier.init) }) {
            for pane in [left, right] {
                if let link = pane.directory.link, !sources.contains(where: { $0.connection === link }) {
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
        status = fileSize(done) + " · " + fileSize(UInt64(min(speed, 1e15))) + "/s"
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
                self.document = EditDocument(directory: src, name: item.name + ".new", body: value)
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
    @State private var transfer: RemoteItem?
    @State private var target: FileDirectory?
    private var locked: Bool { pane.job != nil || other?.job != nil }
    private var dir: FileDirectory { pane.directory }
    private var visible: [RemoteItem] {
        pane.files.filter { (hidden || !$0.name.hasPrefix(".")) &&
            (pane.search.isEmpty || $0.name.localizedCaseInsensitiveContains(pane.search)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            controls.disabled(locked)
            if pane.job != nil {
                VStack {
                    ProgressView(value: pane.progress)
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
                        Text(pane.ready ? "目录为空或无匹配项" : "请选择文件来源").font(.footnote).foregroundStyle(.secondary)
                    }
                }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).clipped()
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
        } message: { item in Text(verbatim: "\(dir.label)\n\(item.name)\n→ \(target?.label ?? "")\n同名文件不会被覆盖。") }
        .alert("文件", isPresented: showing($pane.issue)) { Button("好", role: .cancel) {} }
            message: { Text(pane.issue ?? "") }
    }

    private func copy(_ item: RemoteItem) {
        guard let other, let dest = target, dest.link === other.directory.link, dest.path == other.directory.path, !locked else { return }
        let src = dir
        pane.perform("传输中") { progress in
            try await src.copy(item, to: dest, progress: progress)
            if other.ready && other.directory.link === dest.link { other.browse(dest.path) }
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
                    HStack(spacing: 3) { Text(dir.title).lineLimit(1); Image(systemName: "chevron.down").font(.caption2) }
                }.font(.subheadline.weight(.medium))
                Spacer(minLength: 0)
                Button { pane.browse(dir.path) } label: { Image(systemName: "arrow.clockwise").frame(width: 30, height: 36) }
                    .accessibilityLabel("刷新")
                Menu {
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
            Button { pane.open(item, text: false) } label: {
                HStack(spacing: 6) {
                    Image(systemName: item.directory ? "folder.fill" : "doc").foregroundStyle(Color.clay)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: item.name).font(.subheadline).lineLimit(2)
                        if !item.directory, let size = item.size { Text(fileSize(size)).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 0)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                if !item.directory {
                    if let other, other.ready {
                        Button("复制到另一栏", systemImage: "doc.on.doc") { target = other.directory; transfer = item }
                    }
                    Button("文本编辑与另存", systemImage: "doc.text") { pane.open(item, text: true) }
                    Button("分享", systemImage: "square.and.arrow.up") { pane.open(item, text: false) }
                }
                Button("复制路径") { UIPasteboard.general.string = try? RemotePath.child(item.name, of: dir.path) }
                Button("重命名", systemImage: "pencil") { selected = item; name = item.name; editing = true }
                Button("删除", systemImage: "trash", role: .destructive) { deleting = item }
            } label: { Image(systemName: "ellipsis.circle").frame(width: 34, height: 40) }
        }
    }
}

private struct FileTextEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var file: EditDocument
    let saved: () -> Void
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading) {
                Text(file.directory.label).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                TextField("新文件名", text: $file.name).textFieldStyle(.roundedBorder)
                TextEditor(text: $file.body).font(.body.monospaced())
                Text("UTF-8 · 最大 1 MB · 另存为新文件，保留原件").font(.caption).foregroundStyle(.secondary)
            }.padding().autocorrectionDisabled().textInputAutocapitalization(.never).disabled(busy)
                .navigationTitle("编辑文本").navigationBarTitleDisplayMode(.inline)
                .interactiveDismissDisabled()
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.disabled(busy) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("另存") {
                            busy = true
                            Task {
                                defer { busy = false }
                                do { try await file.directory.save(file.body, as: file.name); saved(); dismiss() }
                                catch { self.error = (error as? FileFailure)?.localizedDescription ?? "写入失败，请检查目录和权限。" }
                            }
                        }.disabled(!RemotePath.valid(file.name) || busy)
                    }
                }
                .alert("另存失败", isPresented: showing($error)) { Button("好") {} } message: { Text(error ?? "") }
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
