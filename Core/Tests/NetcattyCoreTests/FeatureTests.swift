import Foundation
import XCTest
@testable import NetcattyCore

final class FeatureTests: XCTestCase {
    func testTelnetFragmentedNegotiation() {
        var codec = TelnetCodec()
        XCTAssertEqual(codec.feed([65, 13, 255]).text, [65, 13])
        XCTAssertEqual(codec.feed([251]).reply, [])
        let result = codec.feed([1, 0, 66, 255, 255])
        XCTAssertEqual(result.reply, [255, 253, 1])
        XCTAssertEqual(result.text, [66, 255])
        XCTAssertEqual(codec.feed([255, 251, 1]).reply, [])
        XCTAssertEqual(codec.encode([13, 10, 255, 13]), [13, 10, 255, 255, 13, 10])
        XCTAssertEqual(codec.feed([255, 253, 0]).reply, [255, 251, 0])
        XCTAssertEqual(codec.encode([13, 255]), [13, 255, 255])
    }

    func testTelnetWindowAndTerminalType() {
        var codec = TelnetCodec()
        XCTAssertTrue(codec.resize(255, 24).isEmpty)
        XCTAssertEqual(codec.feed([255, 253, 31]).reply,
                       [255, 251, 31, 255, 250, 31, 0, 255, 255, 0, 24, 255, 240])
        XCTAssertEqual(codec.feed([255, 253, 24, 255, 250, 24, 1, 255]).reply, [255, 251, 24])
        let expected: [UInt8] = [255, 250, 24, 0] + Array("xterm-256color".utf8) + [255, 240]
        XCTAssertEqual(codec.feed([240]).reply, expected)
    }

    func testLegacyProfile() throws {
        let json = """
        {"host":{"id":"\(UUID().uuidString)","address":"demo.invalid","label":"","port":2222,
        "user":"test","login":"password"},"credential":{"secret":"sample","passphrase":""}}
        """
        let profile = try JSONDecoder().decode(Profile.self, from: Data(json.utf8))
        XCTAssertEqual(profile.host.transport, .ssh)
        XCTAssertEqual(profile.host.timeout, 20)
        XCTAssertEqual(profile.host.keepAlive, 30)
        XCTAssertEqual(profile.host.startup, "")
        XCTAssertFalse(profile.pinned)
        XCTAssertTrue(profile.tags.isEmpty)
        XCTAssertEqual(profile.group, "")
    }

    func testEncryptedShelfRoundTrip() throws {
        let json = #"""
        {"hosts":[{"id":"web","hostname":"web.invalid","username":"test","identityFileId":"key",
        "hostChain":{"hostIds":["jump"]}},{"id":"jump","hostname":"jump.invalid","username":"a","password":"p"}],
        "keys":[{"id":"key","privateKey":"test-only"}],"snippets":[{"label":"位置","command":"pwd"}]}
        """#
        let shelf = try Shelf().importing(Data(json.utf8)).shelf
        let data = try shelf.archive(password: "示例密码")
        XCTAssertThrowsError(try Shelf().importing(data, password: "other"))
        let restored = try Shelf().importing(data, password: "示例密码").shelf
        XCTAssertEqual(restored.total, 4)
        XCTAssertEqual(try restored.importing(data, password: "示例密码").added, 0)
        let web = try XCTUnwrap(restored.profiles.first { $0.host.address == "web.invalid" })
        XCTAssertEqual(try restored.resolved(web).credential.secret, "test-only")
        XCTAssertEqual(try restored.gateway(web.host)?.host.address, "jump.invalid")
        XCTAssertEqual(restored.snippets.first?.command, "pwd")
    }

    func testStreamRequiresCompletion() throws {
        var stream = CattyStream()
        XCTAssertFalse(try stream.consume(": ping"))
        XCTAssertTrue(try stream.consume(#"data: {"choices":[{"delta":{"content":"你"},"finish_reason":null}]}"#))
        XCTAssertThrowsError(try stream.finish())
        try stream.consume(#"data: {"choices":[{"delta":{"content":"好"},"finish_reason":"stop"}]}"#)
        XCTAssertEqual(try stream.finish(), "你好")
        var partial = CattyStream()
        XCTAssertThrowsError(try partial.consume(#"data: {"choices":[{"finish_reason":"length"}]}"#))
        XCTAssertThrowsError(try partial.finish())
    }

    func testMonitorDeltas() {
        let t = Date(timeIntervalSince1970: 100)
        let first = ServerReading("ticks=100 20\nnet=50 40", previous: nil, time: t)
        XCTAssertNil(first.cpu)
        XCTAssertNil(first.down)
        let next = ServerReading("ticks=200 45\nnet=110 50\nmem=400 100\ndisk=18%",
                                 previous: first, time: t.addingTimeInterval(2))
        XCTAssertEqual(next.cpu, 75)
        XCTAssertEqual(next.memory, 75)
        XCTAssertEqual(next.disk, 18)
        XCTAssertEqual(next.down, 30)
        XCTAssertEqual(next.up, 5)
        XCTAssertNil(ServerReading("ticks=200 45", previous: next).cpu)
        XCTAssertNil(SystemPanel.processes.command(for: "暂停", row: "1 init"))
        XCTAssertNil(SystemPanel.services.command(for: "查看状态", row: "-invalid"))
    }

    func testBackupRequestsWithoutNetwork() throws {
        var backup = RemoteBackup()
        for endpoint in ["http://demo.invalid", "https://u@demo.invalid", "https://demo.invalid/?q=1"] {
            backup.endpoint = endpoint
            XCTAssertThrowsError(try backup.request(for: "a.json", upload: nil))
        }
        backup.endpoint = "https://demo.invalid/folder"
        XCTAssertThrowsError(try backup.request(for: "../a.json", upload: nil))
        let put = try backup.request(for: "a.json", upload: Data([1]))
        XCTAssertEqual(put.url?.path, "/folder/a.json")
        XCTAssertEqual(put.httpMethod, "PUT")
        XCTAssertEqual(put.value(forHTTPHeaderField: "If-None-Match"), "*")
        backup.provider = .s3
        XCTAssertThrowsError(try backup.request(for: "a.json", upload: nil))
        backup.username = "demo"
        backup.secret = "sample"
        let get = try backup.request(for: "a.json", upload: nil, date: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(get.value(forHTTPHeaderField: "x-amz-date"), "19700101T000000Z")
        XCTAssertNil(get.value(forHTTPHeaderField: "If-None-Match"))
    }
}
