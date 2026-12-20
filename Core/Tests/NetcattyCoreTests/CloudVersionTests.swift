import XCTest
import Foundation
@testable import NetcattyCore

private actor FakeCloud {
    var responses: [SyncResponse]
    var requests: [URLRequest] = []
    init(_ responses: [SyncResponse]) { self.responses = responses }
    nonisolated var transport: SyncTransport { { request in try await self.respond(request) } }
    func respond(_ request: URLRequest) throws -> SyncResponse {
        requests.append(request)
        guard !responses.isEmpty else { throw URLError(.badServerResponse) }
        return responses.removeFirst()
    }
}

final class CloudVersionTests: XCTestCase {
    let data = Data(#"{"meta":{"algorithm":"AES-256-GCM"},"payload":"test"}"#.utf8)
    let desktopDescription = "Netcatty Encrypted Vault (DO NOT EDIT MANUALLY)"
    let rawURL = "https://gist.githubusercontent.com/test-user/a11ce/raw/" +
        String(repeating: "b", count: 40) + "/netcatty-vault.json"

    private var gist: RemoteBackup {
        var config = RemoteBackup()
        config.provider = .gist
        config.secret = "example"
        config.record = "a11ce"
        return config
    }

    private func truncatedGist(raw: String, size: Int, truncated: Bool = true) throws -> SyncResponse {
        let file: SyncRow = ["content": "{", "raw_url": raw, "size": size, "truncated": truncated]
        let root: SyncRow = ["id": "a11ce", "public": false, "history": [["version": "one"]],
                             "files": ["netcatty-vault.json": file]]
        return .init(200, data: try JSONSerialization.data(withJSONObject: root), etag: "\"api\"")
    }

    func testVersionGuardedObjectStore() async throws {
        for provider in [RemoteBackup.Provider.webdav, .s3] {
            var config = RemoteBackup()
            config.provider = provider
            config.endpoint = "https://fixture.invalid/target"
            config.username = "example"
            config.secret = "test"
            let cloud = FakeCloud([.init(404), .init(201), .init(200, data: data, etag: "\"v1\""),
                                   .init(200, data: data, etag: "\"v1\""), .init(412)])
            let absent = try await config.readVersion(using: cloud.transport)
            XCTAssertNil(absent.data)
            let id = try await config.writeVersion(data, replacing: absent, using: cloud.transport)
            XCTAssertEqual(id, "netcatty-vault.json")
            let prior = try await config.readVersion(using: cloud.transport)
            do {
                _ = try await config.writeVersion(data, replacing: prior, using: cloud.transport)
                XCTFail("412 was ignored")
            } catch RemoteBackup.Problem.conflict {}
            let requests = await cloud.requests
            XCTAssertEqual(requests.map(\.httpMethod), ["GET","PUT","GET","GET","PUT"])
            XCTAssertEqual(requests[1].value(forHTTPHeaderField: "If-None-Match"), "*")
            XCTAssertEqual(requests[4].value(forHTTPHeaderField: "If-Match"), "\"v1\"")
            XCTAssertNil(requests[4].value(forHTTPHeaderField: "If-None-Match"))
        }
    }

    func testUnsafeWritesAndFailedVerification() async throws {
        var config = RemoteBackup()
        config.endpoint = "https://fixture.invalid/target"
        let cloud = FakeCloud([.init(200, data: data, etag: "W/\"weak\""), .init(404), .init(200), .init(200, data: Data("other".utf8))])
        let weak = try await config.readVersion(using: cloud.transport)
        do {
            _ = try await config.writeVersion(data, replacing: weak, using: cloud.transport)
            XCTFail("weak ETag accepted")
        } catch RemoteBackup.Problem.noValidator {}
        let missing = try await config.readVersion(using: cloud.transport)
        do {
            _ = try await config.writeVersion(data, replacing: missing, using: cloud.transport)
            XCTFail("changed data accepted")
        } catch RemoteBackup.Problem.incomplete {}
        config.record = "other.json"
        do {
            _ = try await config.writeVersion(data, replacing: missing, using: cloud.transport)
            XCTFail("wrong cloud identity")
        } catch RemoteBackup.Problem.conflict {}
    }

    func testPrivateGistCreationAndConcurrentWrite() async throws {
        var config = RemoteBackup()
        config.provider = .gist
        config.secret = "example"
        func fixture(_ revision: String, visible: Bool = false) throws -> SyncResponse {
            let root: SyncRow = ["id":"a11ce", "public":visible, "history":[["version":revision]],
                "files":["netcatty-vault.json":["content":String(decoding: data, as: UTF8.self)]]]
            return .init(200, data: try JSONSerialization.data(withJSONObject: root))
        }
        let first = try fixture("one")
        let cloud = FakeCloud([first, first, first, try fixture("two"), try fixture("public", visible: true)])
        let empty = try await config.readVersion(using: cloud.transport)
        config.record = try await config.writeVersion(data, replacing: empty, using: cloud.transport)
        XCTAssertEqual(config.record, "a11ce")
        let prior = try await config.readVersion(using: cloud.transport)
        do {
            _ = try await config.writeVersion(data, replacing: prior, using: cloud.transport)
            XCTFail("Gist revision changed")
        } catch RemoteBackup.Problem.conflict {}
        do {
            _ = try await config.readVersion(using: cloud.transport)
            XCTFail("public Gist")
        } catch RemoteBackup.Problem.incomplete {}
        let requests = await cloud.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["POST","GET","GET","GET","GET"])
        let payload = try JSONSerialization.jsonObject(with: XCTUnwrap(requests[0].httpBody)) as? SyncRow
        XCTAssertEqual(payload?["public"] as? Bool, false)
        XCTAssertEqual(payload?["description"] as? String, desktopDescription)
        XCTAssertNotNil((payload?["files"] as? SyncRow)?["netcatty-vault.json"])
    }

    func testDiscoveryOnlyListsExactPrivateDesktopVaults() async throws {
        func item(_ id: String, visible: Bool = false, description: String? = nil,
                  name: String = "netcatty-vault.json") -> SyncRow {
            ["id": id, "public": visible, "description": description ?? desktopDescription,
             "files": [name: ["filename": name]]]
        }
        var page = [item("a1"), item("a2", visible: true), item("a3", name: "other.json"),
                    item("a4", description: "Netcatty iOS encrypted backup"), item("../a5")]
        page += Array(repeating: item("ab", description: "unrelated"), count: 100 - page.count)
        let cloud = FakeCloud([
            .init(200, data: try JSONSerialization.data(withJSONObject: page)),
            .init(200, data: try JSONSerialization.data(withJSONObject: [item("a1"), item("b1")]))
        ])
        let config = gist
        let ids = try await config.discoverGists(using: cloud.transport)
        XCTAssertEqual(ids, ["a1", "b1"])
        XCTAssertEqual(config.record, "a11ce")
        let requests = await cloud.requests
        XCTAssertEqual(requests.map { $0.url?.absoluteString }, [
            "https://api.github.com/gists?per_page=100&page=1",
            "https://api.github.com/gists?per_page=100&page=2"
        ])
        for request in requests {
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertTrue(SyncResponse.allowsQuery(request))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer example")
        }
        for url in ["https://fixture.invalid/gists?per_page=100&page=1",
                    "https://api.github.com/gists?per_page=100&page=1&other=true"] {
            XCTAssertFalse(SyncResponse.allowsQuery(URLRequest(url: try XCTUnwrap(URL(string: url)))))
        }
    }

    func testTruncatedOrShortGistReadsRawWithoutAuthorization() async throws {
        for flag in [true, false] {
            let cloud = FakeCloud([try truncatedGist(raw: rawURL, size: data.count, truncated: flag),
                                   .init(200, data: data)])
            let read = try await gist.readVersion(using: cloud.transport)
            XCTAssertEqual(read.data, data)
            let requests = await cloud.requests
            XCTAssertEqual(requests.count, 2)
            let raw = try XCTUnwrap(requests.last)
            XCTAssertEqual(raw.url?.absoluteString, rawURL)
            XCTAssertNil(raw.value(forHTTPHeaderField: "Authorization"))
            XCTAssertNil(raw.value(forHTTPHeaderField: "Cookie"))
        }
    }

    func testGistRejectsUnrelatedRawURLsRedirectsAndPartialContent() async throws {
        for raw in [rawURL + "?q=1", rawURL + "#fragment",
                    rawURL.replacingOccurrences(of: "https://", with: "http://"),
                    rawURL.replacingOccurrences(of: "a11ce", with: "a11cf"),
                    rawURL.replacingOccurrences(of: "gist.githubusercontent.com", with: "fixture.invalid"),
                    rawURL.replacingOccurrences(of: "netcatty-vault.json", with: "other.json")] {
            let cloud = FakeCloud([try truncatedGist(raw: raw, size: data.count)])
            do {
                _ = try await gist.readVersion(using: cloud.transport)
                XCTFail("unexpected raw URL accepted")
            } catch RemoteBackup.Problem.incomplete {}
            let requests = await cloud.requests
            XCTAssertEqual(requests.count, 1)
        }
        for status in [200, 206, 302] {
            let cloud = FakeCloud([try truncatedGist(raw: rawURL, size: data.count),
                                   .init(status, data: Data("{".utf8))])
            do {
                _ = try await gist.readVersion(using: cloud.transport)
                XCTFail("incomplete raw response accepted")
            } catch RemoteBackup.Problem.incomplete { XCTAssertNotEqual(status, 302) }
              catch RemoteBackup.Problem.status(302) { XCTAssertEqual(status, 302) }
            let requests = await cloud.requests
            XCTAssertEqual(requests.count, 2)
        }
    }

    func testLargePrivateGistWriteVerifiedByRawReadback() async throws {
        let payload: SyncRow = ["meta": ["algorithm": "AES-256-GCM"], "payload": String(repeating: "x", count: 1_100_000)]
        let bytes = try JSONSerialization.data(withJSONObject: payload)
        let fixture = try truncatedGist(raw: rawURL, size: bytes.count)
        let cloud = FakeCloud([fixture, fixture, .init(200, data: bytes)])
        var config = gist
        config.record = ""
        let prior = try await config.readVersion(using: cloud.transport)
        let id = try await config.writeVersion(bytes, replacing: prior, using: cloud.transport)
        XCTAssertEqual(id, "a11ce")
        let requests = await cloud.requests
        XCTAssertEqual(requests.map(\.httpMethod), ["POST", "GET", "GET"])
        XCTAssertNil(requests.last?.value(forHTTPHeaderField: "Authorization"))
    }
}
