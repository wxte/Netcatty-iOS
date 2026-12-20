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
    }
}
