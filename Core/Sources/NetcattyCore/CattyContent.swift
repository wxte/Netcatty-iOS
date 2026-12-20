import Foundation

struct CattyStream {
    private(set) var text = ""
    private(set) var finished = false
    private var count = 0

    @discardableResult
    mutating func consume(_ line: String) throws -> Bool {
        guard !finished else { return false }
        count += line.utf8.count + 1
        guard count <= 4_194_304 else { throw CattyError.invalidReply }
        guard line.hasPrefix("data:") else { return false }
        let chunk = line.dropFirst(5).trimmingCharacters(in: .whitespacesAndNewlines)
        if chunk == "[DONE]" { finished = true; return false }
        guard let json = try? JSONSerialization.jsonObject(with: Data(chunk.utf8)) as? [String: Any] else {
            throw CattyError.incomplete
        }
        if let error = json["error"], !(error is NSNull) { throw CattyError.invalidReply }
        guard let choices = json["choices"] as? [[String: Any]], let first = choices.first else { return false }
        if let reason = first["finish_reason"], !(reason is NSNull) {
            guard reason as? String == "stop" else { throw CattyError.incomplete }
            finished = true
        }
        let delta = first["delta"] as? [String: Any]
        guard let fragment = delta?["content"] as? String, !fragment.isEmpty else { return false }
        text += fragment
        return true
    }

    func finish() throws -> String {
        guard finished else { throw CattyError.incomplete }
        let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { throw CattyError.invalidReply }
        return answer
    }
}
