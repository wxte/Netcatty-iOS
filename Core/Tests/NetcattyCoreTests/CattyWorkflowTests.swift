import Foundation
import XCTest
@testable import NetcattyCore

final class CattyWorkflowTests: XCTestCase {
    func testCommonChecksRequireWholeRequest() {
        for request in ["检查下服务器", "请帮我检查一下服务器。", "巡检", "服务器状态", "查看服务器是否正常"] {
            XCTAssertEqual(CattyWorkflow.commonChecks(request), CattyWorkflow.Template.health.panels)
        }
        XCTAssertEqual(CattyWorkflow.commonChecks("检查下磁盘空间"), [.storage])
        for request in ["如何检查下服务器", "不要检查服务器", "查看", "帮我写个脚本检查服务器", "检查下服务器再修改文件"] {
            XCTAssertNil(CattyWorkflow.commonChecks(request))
        }
    }

    @MainActor func testBatchPreservesAllTargetsWithTruncationAndRedaction() async throws {
        XCTAssertNil(CattyWorkflow(targetCount: 7, panels: [.status], repeatSample: false))
        XCTAssertNil(CattyWorkflow(targetCount: 3, panels: SystemPanel.allCases, repeatSample: true))
        let batch = try XCTUnwrap(CattyWorkflow(targetCount: 2, panels: [.status, .storage], repeatSample: true))
        var seen = [CattyWorkflow.Step]()
        let output = try await batch.collect(identities: ["fixture.invalid"], pause: {}) { step in
            seen.append(step)
            if step.target == 1 && step.panel == .storage { return nil }
            return "token=private fixture.invalid " + String(repeating: "a", count: 9000)
        }
        XCTAssertEqual(seen, batch.steps)
        XCTAssertEqual(seen.count, 8)
        XCTAssertLessThan(output.count, 8000)
        XCTAssertFalse(output.contains("private"))
        XCTAssertFalse(output.contains("fixture.invalid"))
        XCTAssertTrue(output.contains("主机 2 · 第 2 次 · 磁盘"))
        XCTAssertTrue(output.contains("读取失败"))
    }

    @MainActor func testUnsupportedToolsRecoverWithoutShellOrRetryingRejectedSteps() async throws {
        let client = CattyClient { request in
            let body = try JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as! [String: Any]
            if body["tools"] != nil {
                return (Data(#"{"error":{"message":"tools not supported"}}"#.utf8), 400)
            }
            let messages = body["messages"] as! [[String: String]]
            if messages.count == 2 {
                return (Data(#"{"choices":[{"message":{"content":"[\"overview\",\"disk\",\"services\"]"}}]}"#.utf8), 200)
            }
            XCTAssertTrue(messages.description.contains("拒绝"))
            XCTAssertFalse(messages.description.contains("dummy-secret"))
            return (Data(#"{"choices":[{"message":{"content":"已停止"}}]}"#.utf8), 200)
        }
        var steps = [CattyOperation]()
        let result = try await client.assist(to: "汇总系统和磁盘的情况", history: [], endpoint: "https://fixture.invalid",
            model: "fixture", apiKey: "", excerpt: nil, effort: nil, mode: .confirm, identities: [], progress: nil) { op in
                steps.append(op)
                return steps.count == 1 ? "token=dummy-secret" : nil
            }
        XCTAssertEqual(steps, [.inspect(.status), .inspect(.storage)])
        XCTAssertEqual(result, "已停止")
    }

    @MainActor func testSuggestDoesNotRunLocalCheck() async throws {
        let client = CattyClient { _ in (Data(#"{"choices":[{"message":{"content":"建议"}}]}"#.utf8),200) }
        let result = try await client.assist(to: "检查下服务器", history: [], endpoint: "https://fixture.invalid",
            model: "fixture", apiKey: "", excerpt: nil, effort: nil, mode: .suggest, identities: [], progress: nil) { _ in
                XCTFail("Suggest mode must not run tools")
                return nil
            }
        XCTAssertEqual(result, "建议")
    }
}
