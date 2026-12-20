import Foundation
import XCTest
@testable import NetcattyCore

private func decision(_ text: String) throws -> (Data, Int) {
    let choice: [String: Any] = ["message":["content": text], "finish_reason":"stop"]
    return (try JSONSerialization.data(withJSONObject: ["choices":[choice]]),200)
}

final class CattyTurnTests: XCTestCase {
    @MainActor func testSameQuestionNextStepDependsOnObservation() async throws {
        for storage in [true, false] {
            let client = CattyClient { request in
                let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! [String: Any]
                if body["tools"] != nil {
                    return (Data(#"{"error":{"message":"model does not support tools"}}"#.utf8),400)
                }
                let messages = body["messages"] as! [[String:String]]
                let last = messages.last?["content"] ?? ""
                XCTAssertFalse(messages.description.contains("dummy-secret"))
                XCTAssertFalse(messages.description.contains("demo.invalid"))
                if last == "检查下服务器" { return try decision(#"{"tool":"inspect","panel":"overview"}"#) }
                if last.contains("disk=98%") { return try decision(#"{"tool":"terminal_execute","command":"df -ih /"}"#) }
                if last.contains("mem=1000 15") { return try decision(#"{"tool":"terminal_execute","command":"free -h"}"#) }
                if last.contains("used-inodes") || last.contains("memory-details") { return try decision(#"{"answer":"完成"}"#) }
                XCTFail("unexpected result")
                throw CattyError.invalidReply
            }
            var trace = [CattyOperation]()
            let response = try await client.assist(to: "检查下服务器", history: [], endpoint: "https://fixture.invalid",
                model: "m", apiKey: "", excerpt: nil, effort: nil, mode: .automatic, identities: ["demo.invalid"], progress: nil) { op in
                trace.append(op)
                if op == .inspect(.status) {
                    return "demo.invalid token=dummy-secret\n" + (storage ? "disk=98%" : "mem=1000 15")
                }
                if case let .diagnostic(task) = op {
                    XCTAssertEqual(task.command, storage ? "df -ih /" : "free -h")
                    return storage ? "used-inodes" : "memory-details"
                }
                XCTFail("Unexpected tool")
                return nil
            }
            XCTAssertEqual(trace.count, 2)
            XCTAssertEqual(response, "完成")
        }
    }

    @MainActor func testNativeFollowupUsesObservedProcessOnly() async throws {
        let client = CattyClient { request in
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! [String: Any]
            let messages = body["messages"] as! [[String:Any]]
            let last = messages.last?["content"] as? String ?? ""
            if last == "usage-details" { return try decision("完成") }
            let second = last.contains("test-service")
            let function = second ? ["name":"terminal_execute","arguments":#"{"command":"ps -p 112"}"#]
                                  : ["name":"inspect","arguments":#"{"panel":"processes"}"#]
            let call: [String:Any] = ["type":"function","id":UUID().uuidString,"function":function]
            let choice: [String:Any] = ["message":["tool_calls":[call]],"finish_reason":"tool_calls"]
            return (try JSONSerialization.data(withJSONObject:["choices":[choice]]),200)
        }
        var trace = [CattyOperation]()
        let result = try await client.assist(to:"排查当前负载",history:[],endpoint:"https://fixture.invalid",
            model:"m",apiKey:"",excerpt:nil,effort:nil,mode:.automatic,identities:[],progress:nil) { op in
                trace.append(op)
                if case .inspect(.processes) = op { return "112 80% test-service" }
                if case let .diagnostic(item) = op { XCTAssertTrue(item.command.hasPrefix("ps -p 112 ")) }
                else { XCTFail("missing process observation") }
                return "usage-details"
            }
        XCTAssertEqual(result, "完成")
        XCTAssertEqual(trace.count, 2)
    }

    func testCommandsRequireTypedParametersAndObservedTargets() {
        for command in ["ps -p 5", "free -h\nuptime", "df > output", "df -h | head -n 2000",
                        "vmstat 1", "docker stats --no-stream abcdef012345", "systemctl show missing.service",
                        "ps -eo pid,pcpu,pmem,comm --sort=-pcpu | head; date", "df /tmp", "free -h | tail -n 1 | head"] {
            XCTAssertNil(CattyDiagnostic(command, observed: []))
        }
        let observed: Set<String> = ["pid:5","unit:test.service","abcdef012345"]
        for command in ["ps -p 5","systemctl show test.service","docker stats --no-stream abcdef012345",
                        "vmstat 1 3", "df -h / | head -n 8", "cat /proc/pressure/io", "iostat -xz 1 2"] {
            XCTAssertTrue(CattyDiagnostic(command, observed: observed) != nil)
        }
        let turn = CattyTurn(mode:.automatic,limit:10,identities:[])
        for text in [#"{"tool":"terminal_execute","command":"uptime","unknown":"x"}"#,
                     #"{"tool":"restart_container","id":"abcdef012345"}"#,
                     #"Here is a step {"tool":"terminal_execute","command":"uptime"}"#,
                     #"{"tool":"inspect","panel":"disk","session":"other"}"#] {
            if case .invalid = turn.decodeDecision(text) {} else { XCTFail("invalid decision was accepted") }
        }
    }

    @MainActor func testDuplicateCallsConvergeWithoutRepeatingCommand() async throws {
        let client = CattyClient { request in
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! [String: Any]
            if body["tools"] != nil { return (Data("tools unsupported".utf8),422) }
            let messages = body["messages"] as! [[String:String]]
            if messages.first?["content"]?.contains("客户端已完成") == true {
                return try decision("已汇总")
            }
            return try decision(#"{"tool":"terminal_execute","command":"uptime"}"#)
        }
        var count = 0
        let result = try await client.assist(to:"最近负载",history:[],endpoint:"https://fixture.invalid",
            model:"m",apiKey:"",excerpt:nil,effort:nil,mode:.automatic,identities:[],progress:nil) { _ in
                count += 1
                return "sample"
            }
        XCTAssertEqual(result, "已汇总")
        XCTAssertEqual(count, 1)
    }

    @MainActor func testUnauthorizedResponseNeverRunsACommand() async throws {
        let client = CattyClient { _ in (Data("tools unsupported".utf8),401) }
        do {
            _ = try await client.assist(to:"检查下服务器",history:[],endpoint:"https://fixture.invalid",model:"m",
                apiKey:"",excerpt:nil,effort:nil,mode:.automatic,identities:[],progress:nil) { _ in
                    XCTFail("No tool after an authentication failure")
                    return nil
                }
            XCTFail("Missing API error")
        } catch let error as CattyError { XCTAssertEqual(error, .http(401)) }
    }
}
