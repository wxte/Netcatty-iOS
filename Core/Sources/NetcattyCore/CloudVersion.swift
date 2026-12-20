import Foundation

public struct CloudVersion: Sendable {
    public let data: Data?
    fileprivate let target: [String]
    fileprivate let etag: String?
    fileprivate let revision: String?
}

extension RemoteBackup {
    private var filename: String { record.isEmpty && provider != .gist ? "netcatty-vault.json" : record }
    private var target: [String] { [provider.rawValue, endpoint, username, region, filename] }

    private func strong(_ tag: String?) -> String? {
        guard let tag, tag.utf8.count >= 2, tag.first == "\"", tag.last == "\"",
              tag.utf8.dropFirst().dropLast().allSatisfy({ $0 == 33 || (35...126).contains($0) }) else { return nil }
        return tag
    }

    private func gistRequest(_ body: Data? = nil) throws -> URLRequest {
        guard !secret.isEmpty, secret.rangeOfCharacter(from: .controlCharacters) == nil,
              record.utf8.count <= 64, record.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw Problem.configuration }
        let path = "https://api.github.com/gists" + (record.isEmpty ? "" : "/" + record)
        guard let url = URL(string: path) else { throw Problem.configuration }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let body {
            guard body.count < 990_000, let content = String(data: body, encoding: .utf8) else { throw ArchiveError.tooLarge }
            request.httpMethod = record.isEmpty ? "POST" : "PATCH"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var fields: SyncRow = ["files": ["netcatty-vault.json": ["content": content]]]
            if record.isEmpty {
                fields["public"] = false
                fields["description"] = "Netcatty encrypted vault"
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        }
        return request
    }

    public func readVersion() async throws -> CloudVersion {
        try await readVersion(using: SyncResponse.live)
    }

    func readVersion(using send: SyncTransport) async throws -> CloudVersion {
        try Task.checkCancellation()
        let absent = CloudVersion(data: nil, target: target, etag: nil, revision: nil)
        if provider == .gist {
            let request = try gistRequest()
            if record.isEmpty { return absent }
            let response = try await send(request)
            let bytes = try response.checked()
            guard let gist = try JSONSerialization.jsonObject(with: bytes) as? SyncRow,
                  gist["id"] as? String == record, gist["public"] as? Bool == false,
                  let history = gist["history"] as? [SyncRow], let rev = history.first?["version"] as? String, !rev.isEmpty,
                  let files = gist["files"] as? [String: SyncRow], let file = files["netcatty-vault.json"],
                  file["truncated"] as? Bool != true, let text = file["content"] as? String, !text.isEmpty
            else { throw Problem.incomplete }
            return CloudVersion(data: Data(text.utf8), target: target, etag: strong(response.etag), revision: rev)
        }
        let response = try await send(request(for: filename, upload: nil))
        if response.status == 404 { return absent }
        let bytes = try response.checked()
        guard response.status == 200, !bytes.isEmpty else { throw Problem.incomplete }
        guard bytes.count <= 16_777_216 else { throw ArchiveError.tooLarge }
        return CloudVersion(data: bytes, target: target, etag: strong(response.etag), revision: nil)
    }

    public func writeVersion(_ data: Data, replacing prior: CloudVersion) async throws -> String {
        try await writeVersion(data, replacing: prior, using: SyncResponse.live)
    }

    func writeVersion(_ data: Data, replacing prior: CloudVersion, using send: SyncTransport) async throws -> String {
        guard prior.target == target else { throw Problem.conflict }
        guard data.count <= 16_777_216, let file = try JSONSerialization.jsonObject(with: data) as? SyncRow,
              let meta = file["meta"] as? SyncRow, meta["algorithm"] as? String == "AES-256-GCM",
              let payload = file["payload"] as? String, !payload.isEmpty else { throw ArchiveError.invalid }
        try Task.checkCancellation()
        var verify = self
        verify.record = filename
        if provider == .gist {
            // Gist has no guaranteed atomic update. Re-check both revision and bytes immediately
            // before PATCH and verify the result, even when the HTTP ETag is weak or absent.
            if !record.isEmpty {
                let current = try await readVersion(using: send)
                guard current.revision == prior.revision, current.data == prior.data else { throw Problem.conflict }
            }
            var req = try gistRequest(data)
            if let tag = prior.etag { req.setValue(tag, forHTTPHeaderField: "If-Match") }
            try Task.checkCancellation()
            let bytes = try await send(req).checked()
            guard let response = try JSONSerialization.jsonObject(with: bytes) as? SyncRow,
                  response["public"] as? Bool == false, let id = response["id"] as? String,
                  !id.isEmpty, record.isEmpty || id == record else { throw Problem.incomplete }
            verify.record = id
        } else {
            var req = try request(for: filename, upload: data)
            if prior.data != nil {
                guard let tag = prior.etag else { throw Problem.noValidator }
                req.setValue(nil, forHTTPHeaderField: "If-None-Match")
                req.setValue(tag, forHTTPHeaderField: "If-Match")
            }
            _ = try await send(req).checked()
        }
        guard try await verify.readVersion(using: send).data == data else { throw Problem.incomplete }
        return verify.record
    }
}
