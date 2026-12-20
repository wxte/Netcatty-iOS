import Foundation
import XCTest
@testable import NetcattyCore

final class CattyTests: XCTestCase {
    let endpoint = "https://example.invalid/v1/"

    func testHistoryAndPrivacy() async throws {
        let client = CattyClient { request in
            XCTAssertEqual(request.url?.path, "/v1/chat/completions")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fake")
            let body = try XCTUnwrap(request.httpBody)
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertNil(payload["tools"])
            let messages = try XCTUnwrap(payload["messages"] as? [[String: String]])
            XCTAssertEqual(messages.dropFirst().compactMap { $0["content"] }, ["之前", "回答", "继续"])
            return (Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"答复"}}]}"#.utf8), 200)
        }
        let text = try await client.reply(to: "继续", history: [.init(.user, "之前"), .init(.assistant, "回答")],
                                          endpoint: endpoint, model: "m", apiKey: "fake")
        XCTAssertEqual(text, "答复")
    }

    func testOnlyExplicitExcerpt() async throws {
        let client = CattyClient { request in
            let body = try XCTUnwrap(request.httpBody)
            XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("selected-only"))
            return (Data(#"{"choices":[{"finish_reason":"stop","message":{"content":"OK"}}]}"#.utf8), 200)
        }
        _ = try await client.reply(to: "问", endpoint: endpoint, model: "m", sharedExcerpt: "selected-only")
    }

    func testModelListAndEffort() async throws {
        let client = CattyClient { request in
            if request.httpMethod == "GET" {
                XCTAssertEqual(request.url?.path, "/v1/models")
                return (Data(#"{"data":[{"id":"model-2"},{"id":"model-1"},{"id":"model-2"},{"id":""}]}"#.utf8), 200)
            }
            let body = try XCTUnwrap(request.httpBody)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
            XCTAssertEqual(json["reasoning_effort"] as? String, "medium")
            return (Data(#"{"choices":[{"message":{"content":"OK"}}]}"#.utf8), 200)
        }
        let names = try await client.models(endpoint: endpoint + "chat/completions")
        XCTAssertEqual(names, ["model-1", "model-2"])
        _ = try await client.reply(to: "问", endpoint: endpoint, model: names[0], reasoningEffort: .medium)
    }

    func testEndpointValidation() throws {
        let url = try CattyClient.url(endpoint + "chat/completions")
        XCTAssertEqual(url.path, "/v1/chat/completions")
        for input in ["http://localhost", "https://a@b.invalid/v1", "https://example.invalid/v1?key=1", ""] {
            XCTAssertThrowsError(try CattyClient.url(input))
        }
    }

    func testRedirectIsRejected() async throws {
        let url = try XCTUnwrap(URL(string: endpoint))
        let next = try XCTUnwrap(URL(string: "https://other.invalid/v1"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: 307, httpVersion: nil,
                                                     headerFields: ["Location": next.absoluteString]))
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: url)
        let result: URLRequest? = await withCheckedContinuation { continuation in
            NoRedirect().urlSession(session, task: task, willPerformHTTPRedirection: response,
                                    newRequest: URLRequest(url: next)) { continuation.resume(returning: $0) }
        }
        XCTAssertNil(result)
    }

    func testErrors() async {
        let cases: [(Int, String, CattyError)] = [
            (200, #"{"choices":[{"finish_reason":"length","message":{"content":"一部分"}}]}"#, .incomplete),
            (200, #"{"choices":[{"finish_reason":"stop","message":{"content":" "}}]}"#, .invalidReply),
            (200, "{}", .invalidReply), (307, "", .http(307)), (401, "private", .http(401))
        ]
        for (status, body, expected) in cases {
            let client = CattyClient { _ in (Data(body.utf8), status) }
            do {
                _ = try await client.reply(to: "问", endpoint: endpoint, model: "m")
                XCTFail("Expected an error")
            } catch { XCTAssertEqual(error as? CattyError, expected) }
        }
    }

    func testCancellation() async {
        let client = CattyClient { _ in throw URLError(.cancelled) }
        do {
            _ = try await client.reply(to: "问", endpoint: endpoint, model: "m")
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
    }
}
