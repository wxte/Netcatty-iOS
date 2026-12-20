import SwiftUI
import NetcattyCore
import UniformTypeIdentifiers

struct FilesScreen: View {
    @Environment(Workspace.self) private var model
    var body: some View {
        NavigationStack {
            Group {
                if let session = model.active, session.state == .online, let link = session.connection {
                    RemoteBrowser(link: link).id(ObjectIdentifier(link))
                } else { ChooseHost() }
            }
            .navigationTitle("文件")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { SessionPicker() }
            }
        }
    }
}

private struct Export: Identifiable {
    let id = UUID()
    let url: URL
}

private struct RemoteBrowser: View {
    let link: Connection
    @State private var path = "."
    @State private var items = [RemoteItem]()
    @State private var operation: Task<Void, Never>?
    @State private var issue: String?
    @State private var upload = false
    @State private var editing = false
    @State private var selected: RemoteItem?
    @State private var name = ""
    @State private var deleting: RemoteItem?
    @State private var export: Export?
    @State private var localDirectory: URL?
    @State private var search = ""
    @State private var showHidden = false

    private var visible: [RemoteItem] {
        items.filter { (showHidden || !$0.name.hasPrefix(".")) &&
            (search.isEmpty || $0.name.localizedCaseInsensitiveContains(search)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Button { browse(RemotePath.parent(path)) } label: {
                    Image(systemName: "arrow.up").frame(width: 36, height: 38)
                }.accessibilityLabel("上一级").disabled(path == "/" || path == "." || operation != nil)
                Text(path).font(.footnote.monospaced()).lineLimit(1).truncationMode(.head)
                Spacer()
                if operation != nil {
                    ProgressView()
                    Button("停止") { operation?.cancel() }.font(.caption)
                } else {
                    Button { browse(path) } label: {
                        Image(systemName: "arrow.clockwise").frame(width: 36, height: 38)
                    }.accessibilityLabel("刷新")
                }
            }.padding(.horizontal, 12)
            List(visible) { item in
                HStack {
                    Button { open(item) } label: {
                        HStack(spacing: 14) {
                            Image(systemName: item.directory ? "folder.fill" : "doc")
                                .font(.title2).foregroundStyle(item.directory ? Color.clay : .secondary)
                                .frame(width: 32)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.name).lineLimit(2)
                                if !item.directory, let size = item.size {
                                    Text(ByteCountFormatter.string(fromByteCount: Int64(clamping: size), countStyle: .file))
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                    Menu {
                        if !item.directory {
                            Button("下载并分享", systemImage: "square.and.arrow.down") { open(item) }
                        }
                        Button("重命名", systemImage: "pencil") {
                            selected = item
                            name = item.name
                            editing = true
                        }
                        Button("删除", systemImage: "trash", role: .destructive) { deleting = item }
                    } label: {
                        Image(systemName: "ellipsis.circle").font(.title3).frame(width: 38, height: 40)
                    }
                }
            }
            .listStyle(.plain)
            .disabled(operation != nil)
            .overlay {
                if visible.isEmpty && operation == nil {
                    ContentUnavailableView("没有可显示的文件", systemImage: "folder")
                }
            }
        }
        .searchable(text: $search, prompt: "搜索当前目录")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("上传文件", systemImage: "arrow.up.doc") { upload = true }
                    Button("新建文件夹", systemImage: "folder.badge.plus") {
                        selected = nil
                        name = ""
                        editing = true
                    }
                    Toggle("显示隐藏文件", isOn: $showHidden)
                } label: { Image(systemName: "plus.circle") }
                .disabled(operation != nil || path == ".")
            }
        }
        .onAppear { if path == "." { browse(".") } }
        .onDisappear { operation?.cancel() }
        .fileImporter(isPresented: $upload, allowedContentTypes: [.data]) { result in
            do {
                let url = try result.get()
                guard !items.contains(where: { $0.name == url.lastPathComponent }) else {
                    issue = "目录中存在同名文件，请先重命名。"
                    return
                }
                perform {
                    try await link.upload(url, to: path)
                    try await refresh(path)
                }
            } catch { issue = error.localizedDescription }
        }
        .sheet(item: $export, onDismiss: clearExport) { file in ShareFile(url: file.url) }
        .alert(selected == nil ? "新建文件夹" : "重命名", isPresented: $editing) {
            TextField("名称", text: $name).autocorrectionDisabled().textInputAutocapitalization(.never)
            Button("确定") {
                let next = name, item = selected
                perform {
                    if let item { try await link.rename(item, to: next, at: path) }
                    else { try await link.makeDirectory(next, at: path) }
                    try await refresh(path)
                }
            }.disabled(!RemotePath.valid(name) || items.contains(where: { $0.name == name }))
            Button("取消", role: .cancel) {}
        }
        .alert("从服务器删除？", isPresented: Binding(get: { deleting != nil },
            set: { if !$0 { deleting = nil } }), presenting: deleting) { item in
            Button("删除", role: .destructive) {
                perform {
                    try await link.remove(item, at: path)
                    try await refresh(path)
                }
            }
            Button("取消", role: .cancel) {}
        } message: { item in Text("\(item.name) 将被永久删除。只允许删除文件或空目录。") }
        .alert("SFTP", isPresented: Binding(get: { issue != nil }, set: { if !$0 { issue = nil } })) {
            Button("好", role: .cancel) {}
        } message: { Text(issue ?? "") }
    }

    private func clearExport() {
        if let localDirectory { try? FileManager.default.removeItem(at: localDirectory) }
        localDirectory = nil
    }

    private func open(_ item: RemoteItem) {
        perform {
            let target = try RemotePath.child(item.name, of: path)
            if item.directory {
                try await refresh(target)
                return
            }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            let url = dir.appendingPathComponent(item.name, isDirectory: false)
            do {
                try await link.download(item, at: path, to: url)
                try Task.checkCancellation()
                localDirectory = dir
                export = Export(url: url)
            } catch {
                try? FileManager.default.removeItem(at: dir)
                throw error
            }
        }
    }

    private func browse(_ next: String) { perform { try await refresh(next) } }

    @MainActor private func refresh(_ next: String) async throws {
        let (absolute, files) = try await link.list(next)
        try Task.checkCancellation()
        if absolute != path { search = "" }
        path = absolute
        items = files
    }

    private func perform(_ action: @escaping @MainActor () async throws -> Void) {
        guard operation == nil else { return }
        operation = Task { @MainActor in
            defer { operation = nil }
            do { try await action() }
            catch is CancellationError {}
            catch let failure as FileFailure { issue = failure.localizedDescription }
            catch { issue = "操作失败，请确认 SFTP 已开启，路径、文件名和读写权限正确。" }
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
