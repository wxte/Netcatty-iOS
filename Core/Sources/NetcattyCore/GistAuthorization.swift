import Foundation

/// User-initiated GitHub OAuth device authorization for the Gist provider.
public struct GistAuthorization: Sendable {
    public enum Failure: LocalizedError {
        case configuration, expired, denied, invalid
        public var errorDescription: String? {
            switch self {
            case .configuration: return "请检查 GitHub OAuth App 的 Client ID 并启用 Device Flow。"
            case .expired: return "GitHub 授权码已过期，请重新申请。"
            case .denied: return "GitHub 未授权 Gist 访问。"
            case .invalid: return "无法完成 GitHub 授权，请稍后重试。"
            }
        }
    }
    public let userCode: String
    private let code: String
    private let client: String
    private let interval: Int
    private let deadline: ContinuousClock.Instant

    static func form(_ values: [String: String]) -> Data {
        var url = URLComponents()
        url.queryItems = values.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return Data((url.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
    }

    private static func request(_ path: String, fields: [String: String]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: "https://github.com/login/" + path)!, timeoutInterval: 25)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = form(fields)
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(for: request, delegate: NoRedirect())
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              data.count <= 16384, let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw Failure.invalid }
        return json
    }

    public static func start(client: String) async throws -> Self {
        guard (8...128).contains(client.utf8.count), client.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") })
        else { throw Failure.configuration }
        let reply = try await request("device/code", fields: ["client_id": client, "scope": "gist"])
        guard let code = reply["device_code"] as? String, !code.isEmpty,
              let user = reply["user_code"] as? String, !user.isEmpty,
              let seconds = reply["expires_in"] as? Int, (1...3600).contains(seconds),
              let interval = reply["interval"] as? Int, (1...3600).contains(interval),
              reply["verification_uri"] as? String == "https://github.com/login/device"
        else { throw Failure.configuration }
        return Self(userCode: user, code: code, client: client, interval: interval,
                    deadline: .now.advanced(by: .seconds(seconds)))
    }

    public func finish() async throws -> String {
        var delay = interval
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .seconds(delay))
            guard ContinuousClock.now < deadline else { break }
            let result = try await Self.request("oauth/access_token", fields: [
                "client_id": client, "device_code": code, "grant_type": "urn:ietf:params:oauth:grant-type:device_code"
            ])
            try Task.checkCancellation()
            switch result["error"] as? String {
            case "authorization_pending": continue
            case "slow_down": delay += 5
            case "expired_token": throw Failure.expired
            case "access_denied": throw Failure.denied
            case nil:
                guard let token = result["access_token"] as? String, !token.isEmpty,
                      let scope = result["scope"] as? String, scope.split(whereSeparator: { $0 == "," || $0 == " " }).contains("gist")
                else { throw Failure.denied }
                return token
            default: throw Failure.invalid
            }
        }
        throw Failure.expired
    }
}
