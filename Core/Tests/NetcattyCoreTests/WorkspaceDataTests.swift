import Foundation
import XCTest
@testable import NetcattyCore

final class WorkspaceDataTests: XCTestCase {
    func testHierarchyEmptyGroupsCountsAndRenaming() throws {
        var a = Profile(), b = Profile(), shelf = Shelf()
        a.group = "区域/欧洲/伦敦"
        b.group = "区域/欧洲"
        shelf.profiles = [a, b]
        shelf.groups = [a.group, b.group, "区域/美洲", "独立"]
        let index = HostFolders(groups: shelf.groups, profiles: shelf.profiles)
        XCTAssertEqual(Set(index.children(of: "")), Set(["区域", "独立"]))
        XCTAssertEqual(index.counts["区域"], 2)
        XCTAssertEqual(index.counts["区域/美洲"], 0)
        XCTAssertEqual(index.rows["区域/欧洲"]?.first?.id, b.id)
        XCTAssertFalse(index.expanded(except: ["区域"]).contains("区域/欧洲"))
        XCTAssertFalse(shelf.canMoveGroup("区域", to: "独立"))
        XCTAssertFalse(shelf.canMoveGroup("区域", to: "区域/新名称"))
        shelf.moveGroup("区域/欧洲", to: "新组")
        XCTAssertEqual(shelf.profiles.map(\.group), ["新组/伦敦", "新组"])
        XCTAssertTrue(shelf.groups.contains("新组/伦敦"))
    }

    func testDesktopNoteMetadataAndUpgrade() throws {
        let raw: SyncRow = ["hosts": [SyncRow](), "keys": [SyncRow](), "snippets": [SyncRow](),
           "noteGroups": ["A/B"], "notes": [["id":"n", "title":"title", "content":"# original", "order":4,
            "updatedAt":99, "createdAt":11, "linkedHostIds":["x"], "color":"gray", "isPinned":true] as SyncRow]]
        let password = "fixture"
        let data = try VaultArchive.seal(JSONSerialization.data(withJSONObject: raw), password: password)
        func sync(_ local: Shelf, _ previous: Data?, _ remote: Data) throws -> SyncPlan {
            try SyncPlan.prepare(local: local, baseline: previous, remote: remote, password: password, device: "ios")
        }
        let upgrade = try sync(Shelf(), data, data)
        XCTAssertNil(upgrade.upload)
        var edited = upgrade.shelf
        XCTAssertEqual(edited.notes.count, 1)
        guard !edited.notes.isEmpty else { return }
        XCTAssertTrue(edited.notes[0].isPinned)
        XCTAssertEqual(edited.notes[0].linkedHostIds, ["x"])
        edited.notes[0].content = "new"
        let plan = try sync(edited, data, data)
        let saved = try VaultArchive.open(plan.checkpoint, password: password)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? SyncRow)
        let note = try XCTUnwrap((root["notes"] as? [SyncRow])?.first)
        XCTAssertEqual(note["color"] as? String, "gray")
        XCTAssertEqual(note["order"] as? Int, 4)
        XCTAssertEqual(note["content"] as? String, "new")
        XCTAssertNil(try sync(plan.shelf, plan.checkpoint, plan.checkpoint).upload)
        var deleting = plan.shelf
        deleting.notes.removeAll()
        let removed = try sync(deleting, plan.checkpoint, plan.checkpoint)
        XCTAssertTrue(removed.shelf.notes.isEmpty)
        XCTAssertEqual(removed.shelf.noteGroups, ["A/B"])
    }
}
