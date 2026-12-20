import SwiftUI
import NetcattyCore

struct HostsView: View {
    @Environment(Workspace.self) private var model
    @AppStorage("fontSize") private var fontSize = 13.0
    @AppStorage("hostLayout") private var layout = "grid"
    @AppStorage("hostSort") private var sort = "manual"
    @AppStorage("hostSingleTap") private var singleTap = true
    @State private var editing: Profile?
    @State private var deleting: Profile?
    @State private var telnet: Profile?
    @State private var query = ""
    @State private var filter = ""
    @State private var transfer = false
    @State private var keyring = false
    @State private var groups = false
    @State private var collapsed = Set<String>()

    @State private var path = ""
    @State private var cloud = false
    @Environment(\.dynamicTypeSize) private var typeSize
    private var filtering: Bool { !query.isEmpty || !filter.isEmpty }

    private func add() {
        var item = Profile()
        item.group = path
        editing = item
    }

    private func quick() {
        model.releaseKeyboard()
        model.quickInput = query
        model.switcherPresented = true
    }

    private var results: [Profile] {
        model.profiles.filter { p in
            let terms = [p.host.name, p.host.address, p.host.user, p.group, p.host.transport.rawValue] + p.tags
            return (filter.isEmpty || p.tags.contains(filter) || p.group == filter || p.group.hasPrefix(filter + "/")) &&
                (query.isEmpty || terms.joined(separator: " ").localizedCaseInsensitiveContains(query))
        }.sorted { a, b in
            if a.pinned != b.pinned { return a.pinned }
            switch sort {
            case "name": return a.host.name.localizedStandardCompare(b.host.name) == .orderedAscending
            case "address": return a.host.address.localizedStandardCompare(b.host.address) == .orderedAscending
            case "group": return a.group.localizedStandardCompare(b.group) == .orderedAscending
            default: return false
            }
        }
    }

    private var filters: [String] {
        Array(Set(model.shelf.groups + model.profiles.flatMap(\.tags))).sorted()
    }

    var body: some View {
        let profiles = results
        let folders = HostFolders(groups: filtering ? [] : model.shelf.groups, profiles: profiles)
        return VStack(spacing: 0) {
            PageHeader("保险库") {
                ChatButton()
                layoutMenu
                Button(action: add) { Image(systemName: "plus.circle.fill").font(.title2).frame(width: 36, height: 44) }
                    .accessibilityIdentifier("addHost").accessibilityLabel("添加主机")
            }
            HStack {
                SearchBox(text: $query, prompt: "搜索或输入 user@host")
                    .submitLabel(.go)
                    .onSubmit { quick() }
                Button(action: quick) {
                    Image(systemName: "bolt.fill").font(.headline)
                        .frame(width: 38, height: 38)
                        .background(Color.clay.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
                }.accessibilityLabel("快速连接").accessibilityIdentifier("quick.open")
                if !filters.isEmpty {
                    Menu {
                        Button("全部主机") { filter = "" }
                        ForEach(filters, id: \.self) { name in Button(name) { filter = name } }
                    } label: {
                        Image(systemName: filter.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                            .font(.title2)
                    }.accessibilityLabel("筛选分组")
                }
            }.padding(.horizontal, 16).padding(.vertical, 10)
            if !filter.isEmpty {
                Button("\(filter)  ×") { filter = "" }.font(.caption.bold()).buttonStyle(.bordered)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !model.sessions.isEmpty && query.isEmpty { sessions }
                    if !query.isEmpty && QuickConnect.parse(query) != nil {
                        Button(action: quick) {
                            Label("连接到 \(query)", systemImage: "bolt").lineLimit(1).truncationMode(.middle)
                        }.buttonStyle(.bordered)
                    }
                    if filtering && profiles.isEmpty { ContentUnavailableView.search(text: query.isEmpty ? filter : query) }
                    else if folders.paths.isEmpty && model.profiles.isEmpty {
                        welcome
                        VStack(spacing: 0) {
                            shortcut("快速连接", "bolt", "临时登录，不保存主机", quick)
                            Divider().padding(.leading, 60)
                            shortcut("云同步", "icloud", "WebDAV、GitHub Gist、S3") { cloud = true }
                            Divider().padding(.leading, 60)
                            shortcut("导入保险库", "square.and.arrow.down", "从桌面版或旧版的备份迁移") { transfer = true }
                        }.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                    }
                    else if layout == "tree" { tree(folders) }
                    else if filtering { hostGrid(profiles, cards: layout == "grid" && !typeSize.isAccessibilitySize) }
                    else { directory(folders) }
                }.padding(.horizontal, 16).padding(.vertical, 8).padding(.bottom, 16)
            }.scrollDismissesKeyboard(.immediately)
        }
        .onChange(of: filters) { if !filters.contains(filter) { filter = "" } }
        .onChange(of: folders.paths) { _, paths in
            if !filtering && !paths.contains(path) { path = "" }
        }
        .sheet(isPresented: $cloud) { NavigationStack { CloudView() } }
        .sheet(item: $editing) { HostEditor(profile: $0) }
        .sheet(isPresented: $keyring) { NavigationStack { KeyRingView() } }
        .sheet(isPresented: $transfer) { NavigationStack { ArchiveView() } }
        .sheet(isPresented: $groups) { NavigationStack { GroupManager() } }
        .alert("删除主机？", isPresented: showing($deleting), presenting: deleting) { item in
            Button("删除", role: .destructive) { model.delete(item) }
            Button("取消", role: .cancel) {}
        } message: { p in Text("断开 \(p.host.name) 的全部会话并删除主机资料。独立密钥保留在密钥库。") }
        .alert("连接 Telnet？", isPresented: showing($telnet), presenting: telnet) { p in
            Button("继续连接") { model.open(p, fontSize: fontSize) }
            Button("取消", role: .cancel) {}
        } message: { p in Text("\(p.host.endpoint) 使用明文传输。请仅在可信网络中手动登录。") }
    }

    private var layoutMenu: some View {
        Menu {
            Picker("视图", selection: $layout) {
                Label("网格", systemImage: "square.grid.2x2").tag("grid")
                Label("列表", systemImage: "list.bullet").tag("list")
                Label("分组树", systemImage: "list.bullet.indent").tag("tree")
            }
            Picker("排序", selection: $sort) {
                Text("手动排序").tag("manual")
                Text("按名称").tag("name")
                Text("按地址").tag("address")
                Text("按分组").tag("group")
            }
            Toggle("轻点直接连接", isOn: $singleTap)
            Divider()
            Button("SSH 密钥", systemImage: "key") { keyring = true }
            Button("管理分组", systemImage: "folder") { groups = true }
            Button("导入与备份", systemImage: "arrow.down.doc") { transfer = true }
        } label: { Image(systemName: "ellipsis.circle").frame(width: 32, height: 44) }
        .accessibilityLabel("保险库选项")
    }

    private var sessions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(model.sessions) { session in
                    Button {
                        model.selection = session.id
                        model.tab = .terminal
                    } label: {
                        HStack(spacing: 6) {
                            Circle().fill(session.state == .online ? Color.mint : Color.secondary)
                                .frame(width: 8, height: 8)
                            Text(session.host.name).font(.footnote.weight(.medium)).lineLimit(1)
                        }.padding(.horizontal, 13).frame(height: 36)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
        }
    }

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 16) {
            NetcattyMark()
            VStack(alignment: .leading, spacing: 6) {
                Text("连接第一台主机").font(.title2.bold())
                Text("保存常用的 SSH 或 Telnet 主机，也可以直接接入桌面版保险库。")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Button(action: add) { Label("新建主机", systemImage: "plus").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large)
        }
        .padding(20).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20))
        .overlay { RoundedRectangle(cornerRadius: 20).strokeBorder(Color.secondary.opacity(0.12)) }
    }

    private func shortcut(_ title: String, _ icon: String, _ description: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon).font(.headline).foregroundStyle(Color.clay).frame(width: 34)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(description).font(.footnote).foregroundStyle(.secondary)
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }.padding(14).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    private func sectionHeading(_ label: String, _ total: Int) -> some View {
        HStack {
            Text(label).font(.subheadline.bold())
            Spacer()
            Text("\(total)").font(.caption.monospacedDigit())
        }.foregroundStyle(.secondary)
    }

    @ViewBuilder private func directory(_ folders: HostFolders) -> some View {
        let paths = folders.children(of: path)
        let items = folders.rows[path] ?? []
        if !folders.paths.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Button("全部主机") { path = "" }.accessibilityIdentifier("folder.root")
                    ForEach(HostFolders.ancestors(path), id: \.self) { p in
                        Image(systemName: "chevron.right").font(.caption2.bold()).foregroundStyle(.secondary)
                        Button(String(p.split(separator: "/").last ?? "")) { path = p }
                            .foregroundStyle(p == path ? Color.primary : Color.clay)
                    }
                }.font(.subheadline.bold()).frame(minHeight: 32)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        if !paths.isEmpty {
            sectionHeading("分组", paths.count)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 290 : 154), spacing: 10)], spacing: 10) {
                ForEach(paths, id: \.self) { p in
                    Button { path = p } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "folder.fill").font(.headline)
                                .foregroundStyle(Color.clay).frame(width: 36, height: 36)
                                .background(Color.clay.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(String(p.split(separator: "/").last ?? "")).font(.subheadline.bold())
                                    .lineLimit(1).truncationMode(.middle)
                                Text("\(folders.counts[p] ?? 0) 台主机").font(.caption).foregroundStyle(.secondary)
                            }
                        }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 15))
                    }.buttonStyle(.plain)
                }
            }
        }
        if !items.isEmpty {
            sectionHeading("主机", items.count)
            hostGrid(items, cards: layout == "grid" && !typeSize.isAccessibilitySize)
        } else if paths.isEmpty {
            Button("在此添加主机", systemImage: "plus", action: add).buttonStyle(.bordered)
        }
    }

    private func tree(_ folders: HostFolders) -> some View {
        LazyVStack(spacing: 12) {
            ForEach(folders.expanded(except: collapsed), id: \.self) { group in
                let inset = CGFloat(min(4, group.filter { $0 == "/" }.count)) * 12
                Button {
                    if !collapsed.insert(group).inserted { collapsed.remove(group) }
                } label: {
                    HStack {
                        Image(systemName: collapsed.contains(group) ? "chevron.right" : "chevron.down")
                        Text(String(group.split(separator: "/").last ?? ""))
                        Spacer()
                        Text("\(folders.counts[group] ?? 0)").foregroundStyle(.secondary)
                    }.font(.subheadline.bold()).padding(.vertical, 6).padding(.leading, inset).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if !collapsed.contains(group), let entries = folders.rows[group] {
                    hostGrid(entries, cards: false).padding(.leading, inset + 8)
                }
            }
            if let ungrouped = folders.rows[""] {
                sectionHeading("未分组", ungrouped.count)
                hostGrid(ungrouped, cards: false)
            }
        }
    }

    private func reorder(_ value: String?, before target: Profile) -> Bool {
        guard let value, let id = UUID(uuidString: value),
              let from = model.profiles.firstIndex(where: { $0.id == id }),
              let to = model.profiles.firstIndex(where: { $0.id == target.id }),
              from != to, model.profiles[from].pinned == target.pinned else { return false }
        model.change { shelf in
            shelf.profiles.move(fromOffsets: IndexSet(integer: from), toOffset: from < to ? to + 1 : to)
        }
        sort = "manual"
        return true
    }

    private func hostGrid(_ entries: [Profile], cards: Bool) -> some View {
        LazyVGrid(columns: cards ? [GridItem(.adaptive(minimum: 158), spacing: 12, alignment: .top)] : [GridItem(.flexible())], spacing: 12) {
            ForEach(entries) { item in
                HostCard(profile: item, cards: cards, singleTap: singleTap, open: {
                    if item.host.transport == .telnet { telnet = item }
                    else { model.open(item, fontSize: fontSize) }
                }, edit: { editing = item }, duplicate: {
                    var copy = item
                    copy.host.id = UUID()
                    copy.sourceID = nil
                    copy.host.label = item.host.name + " 副本"
                    copy.credential = Credential()
                    copy.host.identityID = nil
                    copy.host.proxy?.password = ""
                    copy.host.startup = ""
                    copy.host.environment = nil
                    editing = copy
                }, remove: { deleting = item })
                .draggable(item.id.uuidString)
                .dropDestination(for: String.self) { values, _ in reorder(values.first, before: item) }
            }
        }
    }
}

func showing<Item>(_ item: Binding<Item?>) -> Binding<Bool> {
    Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
}

struct SearchBox: View {
    @Binding var text: String
    let prompt: String
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text).autocorrectionDisabled().textInputAutocapitalization(.never)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
            }
        }.padding(.horizontal, 12).frame(minHeight: 40)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13))
    }
}

private struct HostCard: View {
    @Environment(Workspace.self) private var model
    let profile: Profile
    let cards: Bool
    let singleTap: Bool
    let open: () -> Void
    let edit: () -> Void
    let duplicate: () -> Void
    let remove: () -> Void
    private var host: NetcattyCore.Host { profile.host }
    private var details: String {
        (host.user.isEmpty ? "" : host.user + "@") + host.address + ":" + String(host.port)
    }
    var body: some View {
        let arrangement = cards ? AnyLayout(ZStackLayout(alignment: .topTrailing)) : AnyLayout(HStackLayout(spacing: 4))
        arrangement {
            Button(action: singleTap ? open : edit) {
                let layout = cards ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    HStack(spacing: 7) {
                        Image(systemName: host.transport == .telnet ? "network" : "terminal.fill")
                            .font(.body).foregroundStyle(Color.clay)
                            .frame(width: 36, height: 36)
                            .background(Color.clay.opacity(0.11), in: RoundedRectangle(cornerRadius: 11))
                        .overlay(alignment: .bottomTrailing) {
                            if model.sessions.contains(where: { $0.host.id == host.id && $0.state == .online }) {
                                Circle().fill(.mint).frame(width: 9, height: 9).accessibilityLabel("已连接")
                            }
                        }
                        if cards {
                            Text(host.transport.rawValue.uppercased()).font(.caption2.bold()).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }.padding(.trailing, cards ? 38 : 0)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            if profile.pinned { Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Color.clay) }
                            Text(host.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        }
                        Text(verbatim: details).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if !profile.group.isEmpty || !profile.tags.isEmpty {
                            Text(([profile.group] + profile.tags).filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption2).foregroundStyle(Color.clay).lineLimit(1)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Menu {
                Button("连接", systemImage: "terminal", action: open)
                Button("编辑", systemImage: "pencil", action: edit)
                Button("复制为新主机", systemImage: "doc.on.doc", action: duplicate)
                Button(profile.pinned ? "取消置顶" : "置顶", systemImage: "pin") {
                    var updated = profile
                    updated.pinned.toggle()
                    do { try model.save(updated) } catch { model.problem = error.localizedDescription }
                }
                Button("复制地址", systemImage: "doc.on.doc") { UIPasteboard.general.string = host.address }
                Button("删除", systemImage: "trash", role: .destructive, action: remove)
            } label: { Image(systemName: "ellipsis").frame(width: 40, height: 40).contentShape(Rectangle()) }
        }.padding(12).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: cards ? .topLeading : .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17))
    }
}

struct HostEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var profile: Profile
    @State private var issue: String?
    @State private var original: Profile?
    @State private var fingerprint: String?
    @State private var reset = false
    @State private var showKey = false

    private var saved: Profile? { model.profiles.first { $0.id == profile.id } }
    private var host: NetcattyCore.Host { profile.host }

    @State private var proxy = ProxySettings()
    @State private var proxyPort = "8080"
    @State private var useProxy = false
    @State private var variables = ""
    @State private var tagText = ""
    @State private var port = ""
    private var valid: Bool {
        guard let number = Int(port), (1...65535).contains(number), !host.address.isEmpty else { return false }
        return host.transport == .telnet || (!host.user.isEmpty && (host.login == .password || host.identityID != nil || !profile.credential.secret.isEmpty))
    }
    private var connection: some View {
        Section("连接") {
            Picker("协议", selection: $profile.host.transport) {
                Text("SSH").tag(NetcattyCore.Host.Transport.ssh)
                Text("Telnet").tag(NetcattyCore.Host.Transport.telnet)
            }.pickerStyle(.segmented).onChange(of: host.transport) { _, type in
                if ["22", "23", ""].contains(port) { port = type == .telnet ? "23" : "22" }
                profile.host.jumpIDs = []
                profile.host.identityID = nil
                profile.credential = Credential()
                profile.host.login = .password
                profile.host.startup = ""
                profile.host.user = type == .ssh ? "root" : ""
                if type == .telnet {
                    useProxy = false
                    profile.host.proxy = nil
                    profile.host.proxyProfileID = nil
                    profile.host.environment = nil
                    variables = ""
                }
            }
            TextField("名称（可选）", text: $profile.host.label)
            TextField("主机名或 IP", text: $profile.host.address)
                .keyboardType(.URL)
                .accessibilityIdentifier("host.address")
            HStack {
                Text("端口")
                Spacer()
                TextField("端口", text: $port)
                    .multilineTextAlignment(.trailing).keyboardType(.numberPad)
            }
            if host.transport == .ssh { TextField("用户名", text: $profile.host.user) }
            else { Text("Telnet 使用明文传输，连接后手动登录。").foregroundStyle(.orange).font(.footnote).accessibilityIdentifier("telnet.warning") }
        }
    }

    private var credentials: some View {
        Section {
            Picker("认证", selection: $profile.host.login) {
                Text("密码").tag(NetcattyCore.Host.Login.password)
                Text("SSH 密钥").tag(NetcattyCore.Host.Login.ed25519)
            }.pickerStyle(.segmented)
            if host.login == .password {
                SecureField("密码（留空则连接时询问）", text: $profile.credential.secret).textContentType(.password)
            } else {
                Picker("密钥来源", selection: $profile.host.identityID) {
                    Text("手动填写").tag(UUID?.none)
                    ForEach(model.shelf.keys) { key in Text(key.name).tag(Optional(key.id)) }
                }
                if host.identityID == nil {
                    if showKey || profile.credential.secret.isEmpty {
                        TextEditor(text: $profile.credential.secret).font(.caption.monospaced())
                            .frame(minHeight: 112).onAppear { showKey = true }
                        Button("隐藏私钥") { showKey = false }.disabled(profile.credential.secret.isEmpty)
                    } else { Button("编辑已保存的私钥") { showKey = true } }
                    SecureField("私钥口令（如有）", text: $profile.credential.passphrase)
                }
            }
            ForEach(Array(host.jumpIDs.enumerated()), id: \.element) { index, id in
                HStack {
                    Text("\(index + 1) · " + (model.profiles.first { $0.id == id }?.host.name ?? "失效的跳板"))
                    Spacer()
                    if index > 0 {
                        Button("上移", systemImage: "arrow.up") {
                            profile.host.jumpIDs.swapAt(index - 1, index)
                        }.labelStyle(.iconOnly).buttonStyle(.borderless)
                    }
                    Button("移除", systemImage: "minus.circle", role: .destructive) {
                        profile.host.jumpIDs.removeAll { $0 == id }
                    }.labelStyle(.iconOnly).buttonStyle(.borderless)
                }
            }
            Menu(host.jumpIDs.isEmpty ? "添加跳板机" : "继续添加跳板机") {
                ForEach(model.profiles.filter { $0.host.transport == .ssh && !host.jumpIDs.contains($0.id) &&
                    $0.id != host.id && (host.jumpIDs.isEmpty || $0.host.proxy == nil) }) { p in
                    Button(p.host.name) { profile.host.jumpIDs.append(p.id) }
                }
            }.disabled(useProxy)
            TextField("启动命令（执行前确认）", text: $profile.host.startup, axis: .vertical)
        } header: { Text("SSH 登录") } footer: {
            Text("按连接顺序添加每一级跳板。连接前请分别核对指纹并保存各跳板的登录凭据。")
        }
    }

    private var advanced: some View {
        Section {
            Toggle("使用代理", isOn: $useProxy).disabled(host.jumpID != nil)
            if useProxy {
                Picker("代理配置", selection: $profile.host.proxyProfileID) {
                    Text("单独配置").tag(String?.none)
                    ForEach(model.shelf.proxies) { item in Text(item.label).tag(Optional(item.id)) }
                }
                if host.proxyProfileID == nil {
                    ProxyFields(proxy: $proxy, port: $proxyPort)
                }
            }
            TextField("环境变量，如 LANG=en_US.UTF-8", text: $variables, axis: .vertical)
                .lineLimit(1...8).font(.callout.monospaced())
        } header: { Text("高级连接") } footer: {
            Text("代理与跳板机二选一。代理认证信息可能明文传输，仅使用可信代理。环境变量每行填写一项 NAME=value，生效范围由服务器决定。")
        }
        .onChange(of: proxy.host + "|" + proxyPort) {
            if let old = saved?.host.proxy, proxy.host != old.host || proxyPort != String(old.port) {
                proxy.password = ""
            }
        }
    }

    private var preferences: some View {
        Section("整理与连接选项") {
            HStack {
                TextField("分组", text: $profile.group)
                if !model.shelf.groups.isEmpty {
                    Menu("选择") {
                        ForEach(model.shelf.groups, id: \.self) { name in Button(name) { profile.group = name } }
                    }
                }
            }
            TextField("标签，用逗号分隔", text: $tagText)
            Toggle("置顶", isOn: $profile.pinned)
            Stepper("连接超时  \(host.timeout) 秒", value: $profile.host.timeout, in: 5...120, step: 5)
            if host.transport == .ssh {
                Stepper("登录超时  \(host.authTimeout) 秒", value: $profile.host.authTimeout, in: 5...180, step: 5)
                Stepper(host.keepAlive == 0 ? "TCP 保活关闭" : "TCP 空闲探测  \(host.keepAlive) 秒",
                        value: $profile.host.keepAlive, in: 0...600, step: 10)
            }
        }
    }

    private func save() {
        guard saved == original else { issue = "主机资料已更改，请重新打开核对后再保存。"; return }
        profile.host.port = Int(port) ?? 0
        profile.host.address = host.address.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.host.user = host.user.trimmingCharacters(in: .whitespacesAndNewlines)
        if host.transport == .ssh {
            proxy.port = Int(proxyPort) ?? 0
            if !useProxy { profile.host.proxyProfileID = nil }
            if let id = host.proxyProfileID {
                guard let savedProxy = model.shelf.proxies.first(where: { $0.id == id }) else {
                    issue = "所选代理已不存在，请重新选择。"
                    return
                }
                proxy = savedProxy.config
            }
            if useProxy && !proxy.valid { issue = ProxyFailure.invalid.localizedDescription; return }
            profile.host.proxy = useProxy ? proxy : nil
            var vars = [String: String]()
            for line in variables.split(whereSeparator: \.isNewline) {
                let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                guard pair.count == 2, NetcattyCore.Host.validVariable(pair[0], pair[1]), vars[pair[0]] == nil else {
                    issue = "请检查环境变量的格式、变量名和重复项。"
                    return
                }
                vars[pair[0]] = pair[1]
            }
            profile.host.environment = vars.isEmpty ? nil : vars
        }
        guard host.isValid else { issue = "请检查地址、端口和用户名。"; return }
        profile.group = profile.group.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.tags = tagText.components(separatedBy: CharacterSet(charactersIn: ",，"))
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        if host.identityID != nil || host.transport == .telnet { profile.credential = Credential() }
        do { try model.save(profile); dismiss() } catch { issue = error.localizedDescription }
    }

    var body: some View {
        NavigationStack {
            Form {
                connection
                if host.transport == .ssh { credentials; advanced }
                preferences
                if let saved, let fingerprint {
                    Section("已信任的主机指纹") {
                        Text(saved.host.endpoint).font(.caption)
                        Text(fingerprint).font(.footnote.monospaced()).textSelection(.enabled)
                        Button("重置信任", role: .destructive) { reset = true }
                    }
                }
                if let issue { Text(issue).foregroundStyle(.red) }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle(saved == nil ? "添加主机" : "编辑主机")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() }.accessibilityIdentifier("cancelHost") }
                ToolbarItem(placement: .confirmationAction) { Button("保存", action: save).disabled(!valid) }
            }
            .onChange(of: host.login) {
                profile.credential = Credential()
                profile.host.identityID = nil
                showKey = false
            }
            .onChange(of: host.address + "|" + port) {
                if let saved, host.address != saved.host.address || port != String(saved.host.port) {
                    profile.credential = Credential()
                    profile.host.identityID = nil
                }
            }
            .onAppear {
                original = saved
                port = String(host.port)
                if let savedProxy = host.proxy {
                    if host.proxyProfileID == nil {
                        proxy = savedProxy
                        proxyPort = String(savedProxy.port)
                    }
                    useProxy = true
                }
                variables = (host.environment ?? [:]).sorted { $0.key < $1.key }
                    .map { $0.key + "=" + $0.value }.joined(separator: "\n")
                tagText = profile.tags.joined(separator: ", ")
                if let saved, let key: String = try? Vault.read("host:" + saved.host.endpoint) {
                    fingerprint = SSHFailure.fingerprint(key)
                }
            }
            .alert("确认重置主机指纹？", isPresented: $reset) {
                Button("重置", role: .destructive) {
                    guard let saved else { return }
                    do { try Vault.forgetKey(saved.host); fingerprint = nil }
                    catch { issue = error.localizedDescription }
                }
                Button("取消", role: .cancel) {}
            } message: { Text("该地址上的全部账号都将重新验证。请先向管理员核实新指纹。") }
        }
    }
}
