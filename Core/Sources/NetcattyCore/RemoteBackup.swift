import Foundation
import CryptoKit

public struct RemoteBackup: Codable, Sendable {
    public enum Provider: String, Codable, CaseIterable, Sendable { case webdav = "WebDAV", gist = "GitHub Gist", s3 = "S3" }
    public var provider = Provider.webdav
    public var endpoint = ""
    public var username = ""
    public var secret = ""
    public var region = "us-east-1"
    public var record = ""
    public init() {}

    public enum Problem: LocalizedError {
        case endpoint, configuration, status(Int), incomplete, network, conflict, noValidator
        public var errorDescription: String? {
            switch self {
            case .endpoint: return "请使用 HTTPS，地址中不能含有密码、查询参数或片段。"
            case .configuration: return "请检查服务配置、路径和凭据。"
            case .status(let code): return "云端请求失败（HTTP \(code)）。请确认权限、文件路径和服务区域。"
            case .incomplete: return "云端文件不完整或读回校验失败。"
            case .network: return "无法连接云端，请检查网络或服务地址。"
            case .conflict: return "云端版本或同步目标已改变，请重新同步。"
            case .noValidator: return "云端缺少可用于条件写入的版本标识，已停止覆盖。可改用独立快照。"
            }
        }
    }

    private func url(for name: String) throws -> URL {
        guard let base = URL(string: endpoint), base.scheme?.lowercased() == "https",
              base.host?.isEmpty == false, base.user == nil, base.password == nil,
              base.query == nil, base.fragment == nil else { throw Problem.endpoint }
        guard RemotePath.valid(name), !name.contains("\\") else { throw Problem.configuration }
        return base.appendingPathComponent(name)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 90
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
            guard let http = response as? HTTPURLResponse else { throw Problem.network }
            guard (200..<300).contains(http.statusCode) else { throw Problem.status(http.statusCode) }
            guard http.expectedContentLength <= 18_000_000 else { throw ArchiveError.tooLarge }
            var data = Data()
            for try await byte in bytes {
                guard data.count < 18_000_000 else { throw ArchiveError.tooLarge }
                data.append(byte)
            }
            return data
        } catch is URLError { throw Problem.network }
    }

    private func gist(_ identifier: String, uploading data: Data?) async throws -> [String: Any] {
        guard !secret.isEmpty, !secret.contains(where: \.isNewline), identifier.allSatisfy(\.isHexDigit),
              !identifier.isEmpty || data != nil else { throw Problem.configuration }
        var request = URLRequest(url: URL(string: "https://api.github.com/gists" + (data == nil ? "/" + identifier : ""))!)
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let data {
            guard data.count < 990_000 else { throw ArchiveError.tooLarge }
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "public": false, "description": "Netcatty iOS encrypted backup",
                "files": ["netcatty-vault.json": ["content": String(decoding: data, as: UTF8.self)]]
            ] as [String: Any])
        }
        let response = try await send(request)
        guard let json = try JSONSerialization.jsonObject(with: response) as? [String: Any],
              json["public"] as? Bool == false else { throw Problem.incomplete }
        return json
    }

    // Independent encrypted snapshots. Never PUT into a live desktop sync file.
    public func upload(_ data: Data) async throws -> String {
        guard let envelope = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              envelope["payload"] is String, envelope["meta"] != nil else { throw ArchiveError.invalid }
        var copy = self
        if provider == .gist {
            let result = try await gist("", uploading: data)
            guard let id = result["id"] as? String, !id.isEmpty else { throw Problem.incomplete }
            copy.record = id
        } else {
            copy.record = "netcatty-ios-\(UUID().uuidString.lowercased()).json"
            _ = try await send(request(for: copy.record, upload: data))
        }
        guard try await copy.download() == data else { throw Problem.incomplete }
        return copy.record
    }

    public func download() async throws -> Data {
        if provider == .gist {
            let result = try await gist(record, uploading: nil)
            guard let files = result["files"] as? [String: [String: Any]],
                  let item = files["netcatty-vault.json"], item["truncated"] as? Bool != true,
                  let value = item["content"] as? String else { throw Problem.incomplete }
            return Data(value.utf8)
        }
        return try await send(request(for: record, upload: nil))
    }

    func request(for name: String, upload: Data?, date: Date = Date()) throws -> URLRequest {
        let destination = try url(for: name)
        var request = URLRequest(url: destination)
        request.httpMethod = upload == nil ? "GET" : "PUT"
        request.httpBody = upload
        if upload != nil {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("*", forHTTPHeaderField: "If-None-Match")
        }
        if provider == .webdav {
            if !username.isEmpty || !secret.isEmpty {
                let value = Data((username + ":" + secret).utf8).base64EncodedString()
                request.setValue("Basic " + value, forHTTPHeaderField: "Authorization")
            }
        } else if provider == .s3 {
            guard !secret.isEmpty, !username.isEmpty, !region.isEmpty,
                  (username + region).allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" }),
                  let components = URLComponents(url: destination, resolvingAgainstBaseURL: false),
                  let hostname = components.host else { throw Problem.configuration }
            let clock = DateFormatter()
            clock.locale = Locale(identifier: "en_US_POSIX")
            clock.timeZone = TimeZone(secondsFromGMT: 0)
            clock.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            let stamp = clock.string(from: date), day = String(stamp.prefix(8))
            func hex(_ bytes: some Sequence<UInt8>) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
            func mac(_ key: Data, _ value: String) -> Data {
                Data(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: key)))
            }
            let body = hex(SHA256.hash(data: upload ?? Data()))
            let headers = "host;x-amz-content-sha256;x-amz-date"
            let host = hostname + (components.port.map { ":\($0)" } ?? "")
            let canonical = [request.httpMethod!, components.percentEncodedPath, "",
                             "host:\(host)\nx-amz-content-sha256:\(body)\nx-amz-date:\(stamp)\n",
                             headers, body].joined(separator: "\n")
            let scope = day + "/" + region + "/s3/aws4_request"
            let string = "AWS4-HMAC-SHA256\n\(stamp)\n\(scope)\n" + hex(SHA256.hash(data: Data(canonical.utf8)))
            let signing = mac(mac(mac(mac(Data(("AWS4" + secret).utf8), day), region), "s3"), "aws4_request")
            let authorization = "AWS4-HMAC-SHA256 Credential=\(username)/\(scope), SignedHeaders=\(headers), Signature=\(hex(mac(signing, string)))"
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
            request.setValue(stamp, forHTTPHeaderField: "x-amz-date")
            request.setValue(body, forHTTPHeaderField: "x-amz-content-sha256")
        }
        return request
    }
}
