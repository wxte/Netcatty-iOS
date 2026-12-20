import Foundation
import XCTest
@testable import NetcattyCore

final class SyncMergeTests: XCTestCase {
    private let password = "local-fixture-only"
    private func initial() -> Shelf {
        var p = Profile()
        p.host.address = "example.invalid"
        p.host.label = "Cloud"
        p.sourceID = "desktop"
        var shelf = Shelf()
        shelf.profiles = [p]
        return shelf
    }
    private func prepare(_ shelf: Shelf, _ base: Data?, _ remote: Data?,
                         _ choice: SyncPlan.Resolution = .ask) throws -> SyncPlan {
        try SyncPlan.prepare(local: shelf, baseline: base, remote: remote, password: password, device: "ios", resolve: choice)
    }

    func testMergeFieldsPreservingIdsAndNoOp() throws {
        var a = initial()
        let first = try prepare(a, nil, nil)
        var b = try prepare(Shelf(), nil, first.checkpoint).shelf
        b.profiles[0].host.label = "Desktop"
        let edited = try prepare(b, first.checkpoint, first.checkpoint)
        a.profiles[0].pinned = true
        let both = try prepare(a, first.checkpoint, edited.checkpoint)
        XCTAssertEqual(both.shelf.profiles.first?.id, a.profiles[0].id)
        XCTAssertEqual(both.shelf.profiles.first?.host.label, "Desktop")
        XCTAssertTrue(both.shelf.profiles[0].pinned)
        XCTAssertEqual(both.version, 3)
        XCTAssertNil(try prepare(both.shelf, both.checkpoint, both.checkpoint).upload)
    }

    func testDeletePropagatesToNewDeviceAndConflictStops() throws {
        var item = initial()
        let base = try prepare(item, nil, nil).checkpoint
        let removed = try prepare(Shelf(), base, base)
        XCTAssertTrue(try prepare(item, nil, removed.checkpoint).shelf.profiles.isEmpty)
        XCTAssertTrue(try prepare(item, base, removed.checkpoint).shelf.profiles.isEmpty)
        item.profiles[0].pinned = true
        XCTAssertThrowsError(try prepare(item, base, removed.checkpoint))
        XCTAssertTrue(try prepare(item, base, removed.checkpoint, .remote).shelf.profiles.isEmpty)
        XCTAssertEqual(try prepare(item, base, removed.checkpoint, .local).shelf.profiles.count, 1)
    }

    func testLinkedAddressAndPasswordEditsNeverAutoMerge() throws {
        var a = initial(), b = a
        let base = try prepare(a, nil, nil).checkpoint
        a.profiles[0].credential.secret = "not-a-real-password"
        b.profiles[0].host.address = "changed.invalid"
        let remote = try prepare(b, base, base).checkpoint
        XCTAssertThrowsError(try prepare(a, base, remote))
        let localChoice = try prepare(a, base, remote, .local)
        XCTAssertEqual(localChoice.shelf.profiles[0].host.address, a.profiles[0].host.address)
        let remoteChoice = try prepare(a, base, remote, .remote)
        XCTAssertTrue(remoteChoice.shelf.profiles[0].credential.secret.isEmpty)
        XCTAssertNil(remoteChoice.upload)
    }

    func testUnknownDataAndForeignRecordsSurvive() throws {
        var raw = initial().snapshot()
        let opaque: SyncRow = ["plugin": ["feature": true]]
        var hosts = try XCTUnwrap(raw["hosts"] as? [SyncRow])
        hosts[0]["custom"] = opaque
        raw["hosts"] = hosts
        raw["pluginSidecars"] = opaque
        raw["notes"] = [["id": "n", "title": "kept"]]
        let file = try VaultArchive.seal(JSONSerialization.data(withJSONObject: raw), password: password)
        var shelf = try prepare(Shelf(), nil, file).shelf
        shelf.profiles[0].host.label = "Edited"
        let next = try prepare(shelf, file, file)
        let plain = try VaultArchive.open(next.checkpoint, password: password)
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: plain) as? SyncRow)
        XCTAssertTrue(sameJSON(saved["pluginSidecars"], opaque))
        XCTAssertTrue(sameJSON((saved["hosts"] as? [SyncRow])?.first?["custom"], opaque))
        XCTAssertTrue(sameJSON(saved["notes"], raw["notes"]))
    }

    func testMissingPlaintextWrongPasswordRollbackAndInvalidIDsStop() throws {
        var s = initial()
        let base = try prepare(s, nil, nil).checkpoint
        XCTAssertThrowsError(try prepare(s, base, nil))
        XCTAssertThrowsError(try prepare(s, nil, JSONSerialization.data(withJSONObject: s.snapshot())))
        XCTAssertThrowsError(try prepare(s, nil, s.archive(password: "different")))
        s.profiles[0].host.label = "Updated"
        let next = try prepare(s, base, base).checkpoint
        XCTAssertThrowsError(try prepare(s, next, base))
        s.profiles.append(s.profiles[0])
        XCTAssertThrowsError(try prepare(s, nil, base))
    }

    func testOrderedJumpsSurviveSyncAndRejectLoops() throws {
        var a = initial()
        for name in ["hop-one", "hop-two"] {
            var p = Profile()
            p.host.address = name + ".invalid"
            p.credential.secret = "dummy"
            a.profiles.append(p)
        }
        let path = a.profiles.dropFirst().map(\.id)
        a.profiles[0].host.jumpIDs = path
        let prepared = try prepare(a, nil, nil)
        XCTAssertEqual(try prepared.shelf.gateways(prepared.shelf.profiles[0].host).map(\.id), path)
        var invalid = a.profiles[0].host
        invalid.jumpIDs.append(path[0])
        XCTAssertThrowsError(try a.gateways(invalid))
    }
}
