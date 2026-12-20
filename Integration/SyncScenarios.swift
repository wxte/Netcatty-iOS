import Foundation
@testable import NetcattyCore

func checkConcurrentEdits() throws {
    func merge(_ local: Shelf, _ base: Data?, _ cloud: Data?, _ choice: SyncPlan.Resolution = .ask) throws -> SyncPlan {
        try SyncPlan.prepare(local: local, baseline: base, remote: cloud, password: "local test", device: "phone", resolve: choice)
    }
    var local = Shelf(), host = Profile()
    host.host.address = "fixture.invalid"
    local.profiles = [host]
    let base = try merge(local, nil, nil).checkpoint
    var desktop = try merge(Shelf(), nil, base).shelf
    desktop.profiles[0].host.label = "Desktop"
    let newer = try merge(desktop, base, base).checkpoint
    local.profiles[0].pinned = true
    let both = try merge(local, base, newer)
    precondition(both.shelf.profiles[0].pinned && both.shelf.profiles[0].host.label == "Desktop")
    precondition(both.shelf.profiles[0].id == host.id)
    let deleted = try merge(Shelf(), both.checkpoint, both.checkpoint)
    let thirdDevice = try merge(local, nil, deleted.checkpoint)
    precondition(thirdDevice.shelf.total == 0 && thirdDevice.upload == nil)
    do {
        _ = try merge(local, base, deleted.checkpoint)
        fatalError("delete-versus-edit was not detected")
    } catch SyncFailure.conflict {}
    do {
        _ = try merge(local, base, nil)
        fatalError("unexpected cloud disappearance")
    } catch SyncFailure.missing {}
    let keep = try merge(local, base, deleted.checkpoint, .local)
    precondition(keep.shelf.profiles[0].pinned)
    let next = try merge(keep.shelf, keep.checkpoint, keep.checkpoint)
    precondition(next.upload == nil && !next.changed)
    print("Three-device merge, missing file, deletion propagation, explicit conflict and no-op passed")
}

func checkCatty(_ connection: Connection) async throws {
    let client = CattyClient { request in
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        let messages = body["messages"] as! [[String: Any]]
        if messages.last?["role"] as? String == "tool" {
            let output = messages.last?["content"] as? String ?? ""
            precondition(output.contains("fixture-read") && !output.contains("dummy-secret"))
            return (Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"Read complete"}}]}"#.utf8),200)
        }
        return (Data(#"{"choices":[{"finish_reason":"tool_calls","message":{"tool_calls":[{"id":"one","type":"function","function":{"name":"inspect","arguments":"{\"panel\":\"disk\"}"}}]}}]}"#.utf8),200)
    }
    let response = try await client.assist(to: "Check filesystem", history: [], endpoint: "https://fixture.invalid",
        model: "test", apiKey: "", excerpt: nil, effort: nil, mode: .readOnly, identities: [], progress: nil) { tool in
        precondition(tool == .inspect(.storage))
        return try await connection.performCatty(tool)
    }
    precondition(response == "Read complete")
    print("Catty mock model -> SSH tool -> redacted output -> mock model passed")
    let textOnly = CattyClient { request in
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        if body["tools"] != nil {
            return (Data(#"{"error":{"message":"tools not supported"}}"#.utf8),400)
        }
        let messages = body["messages"] as! [[String: String]]
        let input = messages.map { $0["content"] ?? "" }.joined()
        let last = messages.last?["content"] ?? ""
        precondition(!input.contains("dummy-secret"))
        let decision: String
        if last.contains("fixture-services") {
            precondition(input.contains("fixture-read") && input.contains("fixture-processes") && input.contains("fixture-overview"))
            decision = #"{"answer":"巡检完成"}"#
        } else if last.contains("fixture-processes") {
            decision = #"{"tool":"inspect","panel":"services"}"#
        } else if last.contains("fixture-read") {
            decision = #"{"tool":"terminal_execute","command":"ps -eo pid,pcpu,pmem,comm --sort=-pcpu | head -n 10"}"#
        } else if last.contains("fixture-overview") {
            decision = #"{"tool":"inspect","panel":"disk"}"#
        } else {
            precondition(last == "检查下服务器")
            decision = #"{"tool":"inspect","panel":"overview"}"#
        }
        let choice: [String: Any] = ["message":["content":decision],"finish_reason":"stop"]
        return (try JSONSerialization.data(withJSONObject: ["choices":[choice]]), 200)
    }
    let summary = try await textOnly.assist(to: "检查下服务器", history: [], endpoint: "https://fixture.invalid",
        model: "text-only", apiKey: "", excerpt: nil, effort: nil, mode: .automatic, identities: [], progress: nil) { tool in
        try await connection.performCatty(tool)
    }
    precondition(summary == "巡检完成")
    print("Catty adaptive four-step SSH health check with a text-only provider passed")
}
