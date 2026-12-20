import SwiftUI
import NetcattyCore

struct ProxyManager: View {
    @Environment(Workspace.self) private var model
    @State private var editing: ProxyEntry?
    @State private var deleting: ProxyEntry?
    @State private var message: String?

    var body: some View {
        List {
            Section {
                Button("添加代理", systemImage: "plus") { editing = ProxyEntry() }
                ForEach(model.shelf.proxies) { proxy in
                    Button { editing = proxy } label: {
                        VStack(alignment: .leading) {
                            Text(proxy.label)
                            Text("\(proxy.config.type.rawValue.uppercased()) · \(proxy.config.host):\(proxy.config.port)")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .swipeActions {
                        Button("删除", role: .destructive) { deleting = proxy }
                    }
                }
            } footer: { Text("修改共享代理会影响所有引用它的主机，下次连接生效。代理认证信息可能以明文传输，仅使用受信任的代理。") }
        }
        .navigationTitle("代理配置").navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { ProxyEditor(entry: $0) }
        .alert("删除代理配置？", isPresented: showing($deleting), presenting: deleting) { proxy in
            Button("删除", role: .destructive) {
                if model.profiles.contains(where: { $0.host.proxyProfileID == proxy.id }) {
                    message = "仍有主机使用这个代理，请先解除关联。"
                } else if model.shelf.proxies.contains(proxy) {
                    model.change { $0.proxies.removeAll { $0.id == proxy.id } }
                }
            }
            Button("取消", role: .cancel) {}
        }
        .alert("代理配置", isPresented: showing($message)) { Button("好", role: .cancel) {} }
            message: { Text(message ?? "") }
    }
}

struct ProxyFields: View {
    @Binding var proxy: ProxySettings
    @Binding var port: String
    var body: some View {
        Picker("类型", selection: $proxy.type) {
            Text("HTTP CONNECT").tag(ProxySettings.Kind.http)
            Text("SOCKS5").tag(ProxySettings.Kind.socks5)
        }.onChange(of: proxy.type) { _, kind in
            if ["8080", "1080", ""].contains(port) { port = kind == .http ? "8080" : "1080" }
        }
        TextField("代理地址", text: $proxy.host).keyboardType(.URL)
        TextField("代理端口", text: $port).keyboardType(.numberPad)
        TextField("代理用户名（可选）", text: $proxy.username)
        SecureField("代理密码", text: $proxy.password)
    }
}

private struct ProxyEditor: View {
    @Environment(Workspace.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State var entry: ProxyEntry
    @State private var port = ""
    @State private var original: ProxyEntry?
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                TextField("名称", text: $entry.label)
                ProxyFields(proxy: $entry.config, port: $port)
                if let message { Text(message).foregroundStyle(.red) }
            }
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .navigationTitle("代理详情").navigationBarTitleDisplayMode(.inline)
            .onAppear {
                original = model.shelf.proxies.first { $0.id == entry.id }
                port = String(entry.config.port)
            }
            .onChange(of: entry.config.host + "|" + port) {
                if let old = original?.config, entry.config.host != old.host || port != String(old.port) {
                    entry.config.password = ""
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        entry.config.port = Int(port) ?? 0
                        guard entry.config.valid else { message = ProxyFailure.invalid.localizedDescription; return }
                        var next = model.shelf
                        guard next.proxies.first(where: { $0.id == entry.id }) == original else {
                            message = "代理资料已更改，请重新打开。"
                            return
                        }
                        if let index = next.proxies.firstIndex(where: { $0.id == entry.id }) {
                            next.proxies[index] = entry
                        } else { next.proxies.append(entry) }
                        for i in next.profiles.indices where next.profiles[i].host.proxyProfileID == entry.id {
                            next.profiles[i].host.proxy = entry.config
                        }
                        do { try model.commit(next); dismiss() } catch { message = error.localizedDescription }
                    }.disabled(entry.label.isEmpty)
                }
            }
        }
    }
}
