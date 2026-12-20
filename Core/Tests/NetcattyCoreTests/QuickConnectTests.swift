import XCTest
@testable import NetcattyCore

final class QuickConnectTests: XCTestCase {
    func testDirectSSHAndURI() {
        XCTAssertEqual(QuickConnect.parse("  lab  "),
                       QuickConnect(hostname: "lab", username: nil, port: nil, transport: .ssh))
        let destination = QuickConnect(hostname: "db-1.example", username: "ops", port: 2222, transport: .ssh)
        for input in ["ops@db-1.example:2222", "ssh://ops@db-1.example:2222",
                      "ssh -p 2222 ops@db-1.example", "ssh -l ops -p2222 db-1.example",
                      "SSH\t-l=ops db-1.example -p=2222", "ssh -lops db-1.example:2222"] {
            XCTAssertEqual(QuickConnect.parse(input), destination, input)
        }
    }

    func testCompositeLoginKeepsTheFinalHostAsDestination() {
        let destination = QuickConnect(hostname: "jump", username: "alice@root@10.2.0.8",
                                       port: 2200, transport: .ssh)
        XCTAssertEqual(QuickConnect.parse("alice@root@10.2.0.8@jump:2200"), destination)
        XCTAssertEqual(QuickConnect.parse("ssh -p 2200 alice@root@10.2.0.8@jump"), destination)
        XCTAssertEqual(QuickConnect.parse("ssh -l alice@root@10.2.0.8 jump:2200"), destination)
    }

    func testIPv6PortsRequireBracketsOrASeparateOption() {
        let destination = QuickConnect(hostname: "2001:db8::1", username: "root", port: 65535, transport: .ssh)
        XCTAssertEqual(QuickConnect.parse("root@[2001:db8::1]:65535"), destination)
        XCTAssertEqual(QuickConnect.parse("ssh -p 65535 root@2001:db8::1"), destination)
        XCTAssertEqual(QuickConnect.parse("2001:db8::1:2222"),
                       QuickConnect(hostname: "2001:db8::1:2222", username: nil, port: nil, transport: .ssh))
        XCTAssertEqual(QuickConnect.parse("ssh://[::ffff:192.0.2.1]")?.hostname, "::ffff:192.0.2.1")
    }

    func testTelnetUsesManualLogin() {
        let destination = QuickConnect(hostname: "192.0.2.1", username: nil, port: 2323, transport: .telnet)
        XCTAssertEqual(QuickConnect.parse("telnet 192.0.2.1 2323"), destination)
        XCTAssertEqual(QuickConnect.parse("telnet://192.0.2.1:2323"), destination)
        XCTAssertEqual(QuickConnect.parse("telnet [::1]"),
                       QuickConnect(hostname: "::1", username: nil, port: nil, transport: .telnet))
        XCTAssertNil(QuickConnect.parse("telnet://user@host"))
    }

    func testRejectsCredentialsExtraCommandsAndUnknownOptions() {
        for input in ["alice:secret@host", "ssh://alice:secret@host", "alice%3Asecret@host",
                      "ssh -l user:secret host", "ssh -o Port=22 host", "ssh -i key host", "ssh -A host",
                      "ssh host pwd", "ssh host;pwd", "ssh user@host && pwd", "ssh $(pwd)@host",
                      "telnet host 23 extra", "https://example.com", "ssh://host/path", "ssh://host?user=ops",
                      "ssh host\n", "ops@host\r\nsecret", "ssh\u{2028}host", "host\0.invalid"] {
            XCTAssertNil(QuickConnect.parse(input), input)
        }
    }

    func testRejectsMissingAmbiguousAndMalformedFields() {
        for input in ["", "  ", "ssh", "telnet", "ssh://", "ssh -p", "ssh -l host", "ssh -l= host",
                      "@host", "user@", "a@@b", "a@b@c@d@e", "user name@host", "ssh -l a b@host",
                      "ssh -p 22 host:22", "ssh -p22 -p23 host", "telnet host:23 24", "host:", ":1",
                      "host:0", "host:65536", "host:+22", "ssh -p 22x host", "telnet host -1",
                      "a..b", "-host", "host-", "192.0.2.999", "[host]:22", "[::1", "[::1]22",
                      "[::1]:", "2001:::1", "1:2:3", "192.0.2.1:22:22"] {
            XCTAssertNil(QuickConnect.parse(input), input)
        }
    }
}
