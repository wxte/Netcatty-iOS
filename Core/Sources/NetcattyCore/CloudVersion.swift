import Foundation

public struct CloudVersion: Sendable {
    public let data: Data?
    fileprivate let target: [String]
    fileprivate let etag: String?
    fileprivate let revision: String?
}

private struct SyncGist: Decodable {
    static let description = "Netcatty Encrypted Vault (DO NOT EDIT MANUALLY)"
    static let filename = "netcatty-vault.json"
    // GitHub requires a git clone for larger files. Keep uploads readable by the API.
    static let limit = 10_000_000

    struct File: Decodable {
        let content: String?
        let truncated: Bool?
        let size: Int?
        let raw_url: String?
    }

    struct Revision: Decodable { let version: String }
    let id: String
    let `public`: Bool
    let description: String?
    let history: [Revision]?
    let files: [String: File]?

    static func validID(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 64 && id.allSatisfy { $0.isASCII && $0.isHexDigit }
    }

    var isPrivate: Bool { !self.public && Self.validID(id) }
}

private struct GistSizeError: LocalizedError {
    var errorDescription: String? { "Gist 同步文件超过 10 MB，请改用 WebDAV 或 S3。" }
}

extension RemoteBackup {
    private var filename: String { record.isEmpty && provider != .gist ? SyncGist.filename : record }
    private var target: [String] { [provider.rawValue, endpoint, username, region, filename] }

    private func strong(_ tag: String?) -> String? {
        guard let tag, tag.utf8.count >= 2, tag.first == "\"", tag.last == "\"",
              tag.utf8.dropFirst().dropLast().allSatisfy({ $0 == 33 || (35...126).contains($0) }) else { return nil }
        return tag
    }

    private func gistRequest(_ body: Data? = nil, page: Int? = nil) throws -> URLRequest {
        guard provider == .gist, !secret.isEmpty, secret.rangeOfCharacter(from: .controlCharacters) == nil,
              page != nil || record.isEmpty || SyncGist.validID(record) else { throw Problem.configuration }
        let suffix = page.map { "?per_page=100&page=\($0)" } ?? (record.isEmpty ? "" : "/" + record)
        guard let url = URL(string: "https://api.github.com/gists" + suffix) else { throw Problem.configuration }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + secret, forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        if let body {
            guard body.count <= SyncGist.limit else { throw GistSizeError() }
            guard let content = String(data: body, encoding: .utf8) else { throw ArchiveError.invalid }
            request.httpMethod = record.isEmpty ? "POST" : "PATCH"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var fields: SyncRow = ["files": [SyncGist.filename: ["content": content]]]
            if record.isEmpty {
                fields["public"] = false
                fields["description"] = SyncGist.description
            }
            request.httpBody = try JSONSerialization.data(withJSONObject: fields)
        }
        return request
    }

    /// List desktop sync vaults for explicit selection. Never bind or write during discovery.
    public func discoverGists() async throws -> [String] {
        try await discoverGists(using: SyncResponse.live)
    }

    func discoverGists(using send: SyncTransport) async throws -> [String] {
        var result = [String](), seen = Set<String>()
        var page = 1
        while true {
            try Task.checkCancellation()
            // Generate each page URL locally. A response link never receives the token.
            let response = try await send(gistRequest(page: page))
            let bytes = try response.checked()
            guard response.status == 200, let gists = try? JSONDecoder().decode([SyncGist].self, from: bytes)
            else { throw Problem.incomplete }
            for gist in gists where gist.isPrivate && gist.description == SyncGist.description &&
                gist.files?[SyncGist.filename] != nil && seen.insert(gist.id).inserted {
                result.append(gist.id)
            }
            if gists.count < 100 { return result }
            page += 1
        }
    }

    private func gistContents(_ file: SyncGist.File, using send: SyncTransport) async throws -> Data {
        if let size = file.size, size > SyncGist.limit { throw GistSizeError() }
        let inline = file.content.map { Data($0.utf8) }
        if file.truncated != true, let inline, !inline.isEmpty,
           file.size == nil || file.size == inline.count {
            guard inline.count <= SyncGist.limit else { throw GistSizeError() }
            return inline
        }

        // Only request the versioned file of this Gist. The raw URL contains a blob
        // hash, which can differ from the Gist revision used for concurrent edits.
        guard let raw = file.raw_url, let url = URL(string: raw) else { throw Problem.incomplete }
        let parts = url.pathComponents
        guard parts.count == 6, !parts[1].isEmpty,
              parts[1].utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                  (97...122).contains($0) || $0 == 45 }),
              [40, 64].contains(parts[4].utf8.count), SyncGist.validID(parts[4]),
              raw == "https://gist.githubusercontent.com/\(parts[1])/\(record)/raw/\(parts[4])/\(SyncGist.filename)"
        else { throw Problem.incomplete }
        try Task.checkCancellation()
        // Fresh, anonymous request. SyncResponse.live also disables cookies and redirects.
        let response = try await send(URLRequest(url: url))
        let bytes = try response.checked()
        guard bytes.count <= SyncGist.limit else { throw GistSizeError() }
        guard response.status == 200, !bytes.isEmpty, file.size == nil || file.size == bytes.count
        else { throw Problem.incomplete }
        return bytes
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
            guard response.status == 200, let gist = try? JSONDecoder().decode(SyncGist.self, from: bytes),
                  gist.id == record, gist.isPrivate,
                  let rev = gist.history?.first?.version, !rev.isEmpty,
                  let file = gist.files?[SyncGist.filename]
            else { throw Problem.incomplete }
            let content = try await gistContents(file, using: send)
            return CloudVersion(data: content, target: target, etag: strong(response.etag), revision: rev)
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
            guard let gist = try? JSONDecoder().decode(SyncGist.self, from: bytes), gist.isPrivate,
                  record.isEmpty || gist.id == record else { throw Problem.incomplete }
            verify.record = gist.id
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
