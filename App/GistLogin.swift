import SwiftUI
import NetcattyCore

struct GistLogin: View {
    @Binding var token: String
    @AppStorage("sync.oauth.client") private var client = ""
    @State private var authorizing = false
    @State private var code = ""
    @State private var message = ""
    var body: some View {
        DisclosureGroup("使用 GitHub 设备授权") {
            Text("填写你自己的 OAuth App 的公开 Client ID，需开启 Device Flow。也可直接使用上方令牌。")
                .font(.footnote).foregroundStyle(.secondary)
            TextField("Client ID", text: $client).disabled(authorizing)
            if authorizing {
                if !code.isEmpty {
                    Text(code).font(.title3.monospaced().bold()).textSelection(.enabled)
                    Link("到 GitHub 输入上方代码", destination: URL(string: "https://github.com/login/device")!)
                    Text("仅在 GitHub 官网输入当前代码，并核对应用和 Gist 权限。").font(.footnote)
                } else { ProgressView() }
                Button("取消授权") { authorizing = false; code = "" }
            } else {
                Button("申请设备码") { message = ""; authorizing = true }.disabled(client.isEmpty)
            }
            if !message.isEmpty { Text(message).font(.footnote) }
        }
        .task(id: authorizing) {
            guard authorizing else { return }
            do {
                let auth = try await GistAuthorization.start(client: client)
                try Task.checkCancellation()
                code = auth.userCode
                let result = try await auth.finish()
                try Task.checkCancellation()
                token = result
                message = "已授权。保存同步配置后生效。"
            } catch {
                guard !Task.isCancelled else { return }
                message = (error as? GistAuthorization.Failure)?.localizedDescription ?? "授权请求失败，请检查网络。"
            }
            code = ""
            authorizing = false
        }
        .onDisappear { authorizing = false; code = "" }
    }
}
