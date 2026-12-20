import Foundation
import XCTest
@testable import NetcattyCore

final class CattyAgentTests: XCTestCase {
    func testPermissionsStrictArgumentsAndKnownTargets() {
        let inspect = ["name":"inspect", "arguments":#"{"panel":"overview"}"#]
        let restart = ["name":"restart_container", "arguments":#"{"id":"012345abcdef"}"#]
        let ids: Set<String> = ["012345abcdef"]
        for mode in CattyMode.allCases {
            let query = CattyOperation.parse(inspect, mode: mode, known: [])
            XCTAssertEqual(query != nil, mode != .suggest)
            XCTAssertEqual(mode.requiresApproval(.inspect(.status)), mode == .suggest || mode == .confirm)
            XCTAssertTrue(mode.requiresApproval(.restartContainer("012345abcdef")))
            XCTAssertNil(CattyOperation.parse(restart, mode: mode, known: []))
            XCTAssertEqual(CattyOperation.parse(restart, mode: mode, known: ids) != nil,
                           mode == .confirm || mode == .automatic)
            XCTAssertNil(CattyOperation.parse(["name":"inspect","arguments":#"{"panel":"overview","unknown":"x"}"#],
                                              mode: mode, known: []))
        }
    }

    @MainActor
    func testDeclineStopsRemainingCalls() async throws {
        let client = CattyClient { request in
            let json = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? SyncRow
            if json?["tool_choice"] as? String == "none" {
                return (Data(#"{"choices":[{"message":{"content":"已停止"},"finish_reason":"stop"}]}"#.utf8),200)
            }
            let requests: [SyncRow] = ["a","b"].map { id in
                ["id":id, "type":"function", "function":["name":"inspect", "arguments":#"{"panel":"disk"}"#]]
            }
            let root: SyncRow = ["choices":[["message":["tool_calls":requests],"finish_reason":"tool_calls"] as SyncRow]]
            return (try JSONSerialization.data(withJSONObject: root),200)
        }
        var steps = 0
        let result = try await client.assist(to: "检查", history: [], endpoint: "https://fixture.invalid", model: "m",
            apiKey: "", excerpt: nil, effort: nil, mode: .confirm, identities: [], progress: nil) { _ in
            steps += 1
            return nil
        }
        XCTAssertEqual(steps, 1)
        XCTAssertEqual(result, "已停止")
    }

    func testRedactionBeforeStorageAndTransport() {
        let result = CattyPrivacy.redact("ssh-node 192.0.2.3 token=test-value\n-----BEGIN PRIVATE KEY-----\nkey material",
                                         identities: ["ssh-node"])
        for hidden in ["ssh-node","192.0.2.3","test-value","key material"] { XCTAssertFalse(result.contains(hidden)) }
    }

    func testToolStepsAreOptionalInOldConversations() throws {
        let old = #"{"role":"user","content":"hello","id":"45D2E8F2-1C53-4405-8FFE-87814F39F579"}"#
        XCTAssertNil(try JSONDecoder().decode(ChatMessage.self, from: Data(old.utf8)).steps)
    }
}
