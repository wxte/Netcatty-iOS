import Foundation

/// Keep HTTP separate from version checks so tests never require cloud credentials.
typealias SyncTransport = @Sendable (URLRequest) async throws -> SyncResponse

struct SyncResponse: Sendable {
    let status: Int
    let data: Data
    let etag: String?

    init(_ status: Int, data: Data = Data(), etag: String? = nil) {
        self.status = status
        self.data = data
        self.etag = etag
    }

    func checked() throws -> Data {
        switch status {
        case 409, 412: throw RemoteBackup.Problem.conflict
        case 200..<300: return data
        default: throw RemoteBackup.Problem.status(status)
        }
    }

    static func allowsQuery(_ request: URLRequest) -> Bool {
        guard let url = request.url, let query = url.query else { return true }
        return request.httpMethod == "GET" && url.host == "api.github.com" && url.port == nil &&
            url.path == "/gists" && query.wholeMatch(of: #/per_page=100&page=[1-9][0-9]*/#) != nil
    }

    static let live: SyncTransport = { request in
        guard let url = request.url, url.scheme?.lowercased() == "https",
              url.host?.isEmpty == false, url.user == nil, url.password == nil,
              allowsQuery(request), url.fragment == nil else { throw RemoteBackup.Problem.endpoint }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = 90
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        do {
            try Task.checkCancellation()
            let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirect())
            guard let http = response as? HTTPURLResponse else { throw RemoteBackup.Problem.network }
            guard (200..<300).contains(http.statusCode) else { return SyncResponse(http.statusCode) }
            let limit = 18_000_000
            guard http.expectedContentLength <= limit else { throw ArchiveError.tooLarge }
            var data = Data()
            for try await byte in bytes {
                guard data.count < limit else { throw ArchiveError.tooLarge }
                data.append(byte)
            }
            try Task.checkCancellation()
            return SyncResponse(http.statusCode, data: data, etag: http.value(forHTTPHeaderField: "ETag"))
        } catch is URLError {
            try Task.checkCancellation()
            throw RemoteBackup.Problem.network
        }
    }
}
