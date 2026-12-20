import XCTest
@testable import NetcattyCore

final class FileReplacementTests: XCTestCase {
    private enum Failure: Error { case exists, interrupted }

    private func exercise(conflict: Bool = false, interrupt: Bool = false, concurrent: Bool = false) async throws {
        let plan = try FileReplacement(name: "file.txt", directory: "/data")
        var files = [plan.original: "old", plan.staged: "new"]
        do {
            try await plan.commit { path in
                if path == plan.backup && conflict { files[path] = "changed" }
                guard files[path] == "old" else { throw FileFailure.conflict }
            } rename: { from, to in
                if from == plan.staged && concurrent { files[plan.original] = "another writer" }
                guard files[to] == nil else { throw Failure.exists }
                if from == plan.staged && interrupt { throw Failure.interrupted }
                files[to] = files.removeValue(forKey: from)
            }
            XCTAssertFalse(conflict || interrupt || concurrent)
            XCTAssertEqual(files[plan.original], "new")
            XCTAssertEqual(files[plan.backup], "old")
        } catch FileFailure.recovery(let path) {
            XCTAssertTrue(concurrent)
            XCTAssertEqual(path, plan.backup)
            XCTAssertEqual(files[path], "old")
            XCTAssertEqual(files[plan.original], "another writer")
        } catch {
            XCTAssertTrue(interrupt || conflict)
            XCTAssertEqual(files[plan.original], conflict ? "changed" : "old")
            XCTAssertNil(files[plan.backup])
        }
    }

    func testSavePreservesBackup() async throws { try await exercise() }
    func testChangedBetweenChecksRestored() async throws { try await exercise(conflict: true) }
    func testFailedInstallRestoresOriginal() async throws { try await exercise(interrupt: true) }
    func testConcurrentCreationKeepsBothCopies() async throws { try await exercise(concurrent: true) }

    func testTerminalPathIsQuotedAndHasNoReturn() throws {
        XCTAssertEqual(try RemotePath.changeDirectoryInput("/a b/c'd"), "cd '/a b/c'\\''d'")
        XCTAssertEqual(try RemotePath.changeDirectoryInput("/"), "cd '/'")
        for path in [".", "/a/..", "/a\nb", "/a\rb", "/a\u{2028}b", "/a\u{1b}b"] {
            XCTAssertThrowsError(try RemotePath.changeDirectoryInput(path))
        }
    }
}
