import XCTest
@testable import NetcattyCore

final class CoreTests: XCTestCase {
    func testHost() {
        var host = NetcattyCore.Host()
        XCTAssertFalse(host.isValid)
        host.address = "test.example"
        XCTAssertTrue(host.isValid)
        host.port = 65536
        XCTAssertFalse(host.isValid)
    }

    func testPinAndFingerprint() throws {
        let key = "ssh-ed25519 YWJj"
        XCTAssertEqual(SSHFailure.fingerprint(key), "SHA256:ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0")
        XCTAssertThrowsError(try SSHFailure.check(key, pinned: nil)) { error in
            guard case SSHFailure.unknownHost(let found) = error else { return XCTFail() }
            XCTAssertEqual(found, key)
        }
        XCTAssertThrowsError(try SSHFailure.check(key, pinned: "other"))
        XCTAssertNoThrow(try SSHFailure.check(key, pinned: key))
    }

    func testFileNamesAndPaths() throws {
        for invalid in [".", "..", "", "/etc", "../tmp", "foo/bar", "a\u{0}b", "a\nb"] {
            XCTAssertThrowsError(try RemotePath.child(invalid, of: "/home"))
        }
        XCTAssertEqual(try RemotePath.child("数据 01", of: "/"), "/数据 01")
        XCTAssertEqual(try RemotePath.child(".zshrc", of: "/home"), "/home/.zshrc")
        XCTAssertEqual(RemotePath.parent("/a/b"), "/a")
        XCTAssertEqual(RemotePath.parent("/"), "/")
    }

    func testExclusiveAlerts() {
        for enabled in [true, false] {
            for background in [true, false] {
                for live in [true, false] {
                    let expected: AlertRoute = enabled && background ? (live ? .activity : .notification) : .none
                    XCTAssertEqual(AlertRoute.choose(enabled: enabled, background: background, live: live), expected)
                }
            }
        }
    }
}
