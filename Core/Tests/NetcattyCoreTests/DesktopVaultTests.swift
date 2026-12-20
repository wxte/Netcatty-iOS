import Foundation
import XCTest
@testable import NetcattyCore

final class DesktopVaultTests: XCTestCase {
    private let fixture = Data(#"""
    {
      "hosts": [
        {"id":"jump","hostname":"jump.invalid","username":"ops","password":"jump-test"},
        {"id":"app","hostname":"app.invalid","group":"Team/Web","custom":{"feature":true}},
        {"id":"manual","hostname":"other.invalid","group":"Team/Web","username":"alice","password":"manual-test",
         "hostChain":{"hostIds":[]}},
        {"id":"relay-host","hostname":"files.invalid","identityId":"key-login","proxyProfileId":"relay"},
        {"id":"legacy","hostname":"rdp.invalid","protocol":"rdp","rdpConfig":{"colorDepth":24}},
        {"id":"missing","hostname":"missing.invalid","username":"ops","hostChain":{"hostIds":["gone"]}}
      ],
      "groupConfigs": [
        {"path":"Team","identityId":"login","port":2200,"hostChain":{"hostIds":["jump"]}},
        {"path":"Team/Web","port":2222,"startupCommand":"pwd"}
      ],
      "identities": [
        {"id":"login","username":"deploy","authMethod":"password","password":"identity-test"},
        {"id":"key-login","username":"deploy-key","authMethod":"key","keyId":"k"},
        {"id":"proxy","username":"proxy-ops","authMethod":"password","password":"proxy-test"}
      ],
      "keys": [{"id":"k","label":"Key","privateKey":"key-test","custom":"extension"}],
      "proxyProfiles": [
        {"id":"relay","label":"Relay","config":{"type":"socks5","host":"relay.invalid","port":1080,"identityId":"proxy"}},
        {"id":"foreign","config":{"type":"command","command":"opaque"}}
      ],
      "snippets": [
        {"id":"script","kind":"script","language":"javascript","command":"await nct.screen.waitForPrompt()","package":"Ops"},
        {"id":"command","label":"Date","command":"date","package":"Ops/Date","noAutoRun":false,"tags":["daily"]}
      ],
      "snippetPackages":["Ops","Ops/Date","Empty"], "customGroups":["Team","Team/Web"],
      "settings":{"ai":{"providers":[{"apiKey":"ignore-test"}]}},"aiSessions":[{"id":"do-not-import"}]
    }
    """#.utf8)

    func testInheritedLoginNestedGroupsProxyAndOpaqueRecords() throws {
        let imported = try Shelf().importing(fixture).shelf
        let shelf = try JSONDecoder().decode(Shelf.self, from: JSONEncoder().encode(imported))
        XCTAssertEqual(shelf.profiles.count, 4)
        XCTAssertEqual(shelf.identities.count, 3)
        let app = try XCTUnwrap(shelf.profiles.first { $0.sourceID == "app" })
        XCTAssertEqual(app.host.port, 2222)
        XCTAssertEqual(app.host.startup, "pwd")
        XCTAssertEqual(app.host.user, "deploy")
        XCTAssertEqual(try shelf.resolved(app).credential.secret, "identity-test")
        XCTAssertEqual(try shelf.gateways(app.host).first?.host.address, "jump.invalid")
        let manual = try XCTUnwrap(shelf.profiles.first { $0.sourceID == "manual" })
        XCTAssertEqual(manual.host.user, "alice")
        XCTAssertTrue(manual.host.jumpIDs.isEmpty)
        let relay = try XCTUnwrap(shelf.profiles.first { $0.sourceID == "relay-host" })
        XCTAssertEqual(try shelf.resolved(relay).credential.secret, "key-test")
        XCTAssertEqual(relay.host.proxy?.username, "proxy-ops")
        XCTAssertEqual(relay.host.proxy?.password, "proxy-test")
        XCTAssertEqual(shelf.snippets.map(\.command), ["date"])
        XCTAssertEqual(shelf.snippets.first?.group, "Ops/Date")
        XCTAssertEqual(shelf.desktopScripts.map(\.group), ["Ops"])
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? SyncRow)
        let exported = shelf.snapshot()
        for table in ["hosts","keys","proxyProfiles","snippets","identities","groupConfigs","snippetPackages"] {
            XCTAssertTrue(sameJSON(exported[table], original[table]), table)
        }
        XCTAssertNil(exported["settings"])
        XCTAssertNil(exported["aiSessions"])
    }

    func testLocalFieldsNeverExpandAReferenceIntoCredentials() throws {
        var local = try Shelf().importing(fixture).shelf
        local.profiles[1].host.label = "renamed"
        local.proxies[0].label = "new relay name"
        local.snippets[0].group = "New"
        let archive = try local.archive(password: "test-only")
        let plain = try VaultArchive.open(archive, password: "test-only")
        let raw = try XCTUnwrap(JSONSerialization.jsonObject(with: plain) as? SyncRow)
        let host = try XCTUnwrap((raw["hosts"] as? [SyncRow])?.first { $0["id"] as? String == "app" })
        XCTAssertEqual(host["label"] as? String, "renamed")
        for key in ["password","port","username","hostChain","identityId"] { XCTAssertNil(host[key], key) }
        let proxy = try XCTUnwrap((raw["proxyProfiles"] as? [SyncRow])?.first?["config"] as? SyncRow)
        XCTAssertEqual(proxy["identityId"] as? String, "proxy")
        XCTAssertNil(proxy["password"])
        let restored = try Shelf().importing(archive, password: "test-only").shelf
        XCTAssertEqual(restored.snippets[0].group, "New")
        XCTAssertEqual(restored.desktopScripts.count, 1)
        XCTAssertEqual(restored.profiles[1].host.jumpIDs, [restored.profiles[0].id])
        XCTAssertEqual(try restored.importing(archive, password: "test-only").added, 0)
    }

    func testMissingOrUnsupportedRoutesAndCredentialsAreNeverDowngraded() throws {
        let data = Data(#"""
        {"hosts":[
            {"id":"a","hostname":"a","username":"demo","hostChain":{"wrong":["b"]}},
            {"id":"b","hostname":"b","username":"demo","hostChaining":"old"},
            {"id":"c","hostname":"c","username":"demo","proxyProfileId":"relay"},
            {"id":"d","hostname":"d","username":"demo","identityId":"gone"},
            {"id":"e","hostname":"e","username":"demo","authMethod":"certificate"},
            {"id":"f","hostname":"f","group":"G","username":"demo"},
            {"id":"g","hostname":"g","group":"G","username":"demo","directProxy":true}
          ],"groupConfigs":[{"path":"G","proxyProfileId":"relay"}],
          "proxyProfiles":[{"id":"relay","config":{"type":"http","host":"proxy","port":1080,"identityId":"missing"}}]}
        """#.utf8)
        let shelf = try Shelf().importing(data).shelf
        XCTAssertEqual(shelf.profiles.compactMap(\.sourceID), ["g"])
        XCTAssertEqual((shelf.snapshot()["hosts"] as? [SyncRow])?.count, 7)
    }

    func testDesktopEditsRemainLinkedThroughCloudMerge() throws {
        let password = "test-only"
        let base = try VaultArchive.seal(fixture, password: password)
        func prepare(_ local: Shelf, _ baseline: Data?, _ remote: Data) throws -> SyncPlan {
            try SyncPlan.prepare(local: local, baseline: baseline, remote: remote, password: password, device: "native")
        }
        let first = try prepare(Shelf(), nil, base)
        XCTAssertNil(first.upload)
        var local = first.shelf
        local.profiles[1].pinned = true
        let changed = String(decoding: fixture, as: UTF8.self)
            .replacingOccurrences(of: "identity-test", with: "updated-test")
            .replacingOccurrences(of: "2222", with: "2244")
        let remote = try VaultArchive.seal(Data(changed.utf8), password: password, version: 2)
        let plan = try prepare(local, base, remote)
        XCTAssertTrue(plan.shelf.profiles[1].pinned)
        XCTAssertEqual(plan.shelf.profiles[1].host.port, 2244)
        XCTAssertEqual(try plan.shelf.resolved(plan.shelf.profiles[1]).credential.secret, "updated-test")
        XCTAssertEqual(plan.shelf.desktopScripts.count, 1)
        XCTAssertNil(try prepare(plan.shelf, plan.checkpoint, plan.checkpoint).upload)
    }

    func testMovingAnInheritedHostRetainsTheRouteAndIdentityReference() throws {
        var shelf = try Shelf().importing(fixture).shelf
        shelf.profiles[1].group = "Other"
        let row = try XCTUnwrap((shelf.snapshot()["hosts"] as? [SyncRow])?[1])
        XCTAssertEqual(row["identityId"] as? String, "login")
        XCTAssertNil(row["password"])
        XCTAssertEqual((row["hostChain"] as? SyncRow)?["hostIds"] as? [String], ["jump"])
        let restored = try Shelf().importing(JSONSerialization.data(withJSONObject: shelf.snapshot())).shelf
        XCTAssertEqual(restored.profiles[1].host.jumpIDs, [restored.profiles[0].id])
        XCTAssertEqual(restored.profiles[1].host.port, 2222)
        var inner = Profile(), outer = Profile()
        inner.host.address = "inner.invalid"
        inner.host.jumpIDs = [restored.profiles[0].id]
        inner.credential.secret = "test-only"
        outer.host.address = "outer.invalid"
        outer.host.jumpIDs = [inner.id]
        shelf.profiles += [inner, outer]
        XCTAssertThrowsError(try shelf.gateways(outer.host))
    }

    func testGlobalRouteSurvivesWithoutImportingDeviceSettings() throws {
        let data = Data(#"""
        {"hosts":[{"id":"a","hostname":"a","username":"u"},{"id":"b","hostname":"b","username":"u","directProxy":true}],
         "settings":{"defaultProxyProfileId":"proxy","ai":{"apiKey":"ignore-test"}},
         "proxyProfiles":[{"id":"proxy","config":{"type":"http","host":"proxy","port":8888}}]}
        """#.utf8)
        let shelf = try Shelf().importing(data).shelf
        XCTAssertNil(shelf.snapshot()["settings"])
        let copy = try Shelf().importing(JSONSerialization.data(withJSONObject: shelf.snapshot())).shelf
        XCTAssertEqual(copy.profiles[0].host.proxyProfileID, "proxy")
        XCTAssertNil(copy.profiles[1].host.proxy)
        let conflicting = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "8888", with: "8889")
        XCTAssertThrowsError(try copy.importing(Data(conflicting.utf8)))
        let synced = try Shelf().importing(data, password: "", syncing: true).shelf
        XCTAssertNil((synced.snapshot()["hosts"] as? [SyncRow])?.first?["proxyProfileId"])
        let backup = try synced.archive(password: "portable")
        let restored = try Shelf().importing(backup, password: "portable").shelf
        XCTAssertEqual(restored.profiles[0].host.proxyProfileID, "proxy")
        XCTAssertNil(restored.profiles[1].host.proxy)
    }

    func testV2GroupPathsIdentitiesScriptsAndPackageRegisters() throws {
        let empty = SyncRow()
        let state: SyncRow = ["vector": empty, "dotOrigins": empty, "hlc":["wallTime":0,"logical":0],
                              "collections":empty, "stringCollections":empty, "settings":empty]
        let envelope: SyncRow = ["schemaVersion": 2, "encoding":"materialized-winner-v1", "state":state]
        let start: SyncRow = ["convergentSync":envelope]
        var editor = try ReplicaEditor(root: start, previous: empty, device: "desktop", now: 10)
        var raw = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture) as? SyncRow)
        raw["settings"] = nil
        raw["aiSessions"] = nil
        raw["convergentSync"] = try editor.apply(from: start, to: raw)
        let base = try VaultArchive.seal(JSONSerialization.data(withJSONObject: raw), password: "v2-test", schema: 2)
        func prepare(_ shelf: Shelf, _ previous: Data?, _ remote: Data) throws -> SyncPlan {
            try SyncPlan.prepare(local: shelf, baseline: previous, remote: remote, password: "v2-test", device: "ios")
        }
        let first = try prepare(Shelf(), nil, base)
        XCTAssertNil(first.upload)
        var local = first.shelf
        local.snippets[0].group = "New"
        local.profiles[1].host.label = "App"
        let merged = try prepare(local, base, base)
        let bytes = try VaultArchive.open(merged.checkpoint, password: "v2-test")
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? SyncRow)
        for name in ["identities","groupConfigs","snippetPackages","proxyProfiles"] {
            XCTAssertTrue(sameJSON(saved[name], raw[name]), name)
        }
        XCTAssertTrue(sameJSON((saved["snippets"] as? [SyncRow])?.first, (raw["snippets"] as? [SyncRow])?.first))
        let sync = try XCTUnwrap(saved["convergentSync"] as? SyncRow)
        let replica = try XCTUnwrap(sync["state"] as? SyncRow)
        let collections = try XCTUnwrap(replica["collections"] as? [String: SyncRow])
        let groups = try XCTUnwrap(collections["groupConfigs"]?["entities"] as? [String: SyncRow])
        XCTAssertTrue(groups.keys.contains("Team/Web"))
        let origins = try XCTUnwrap(replica["dotOrigins"] as? [String: [String: String]])
        XCTAssertTrue(origins["ios"]?.values.contains(#"["entity-field","snippets","command","package"]"#) == true)
        XCTAssertNil(try prepare(merged.shelf, merged.checkpoint, merged.checkpoint).upload)
    }

    func testUpgradeDoesNotWriteLegacyDefaultsOverReferences() throws {
        let raw = Data(#"""
        {"hosts":[{"id":"h","username":"root","hostname":"app.invalid","group":"Team"}],
         "keys":[],"customGroups":["Team"],"groupConfigs":[{"path":"Team","port":2222,"identityId":"login"}],
         "identities":[{"id":"login","authMethod":"password","username":"ops","password":"test-only"}],
         "snippets":[{"id":"s","kind":"script","command":"nct.log('test')"},
                     {"id":"c","command":"date","package":"Dates"}]}
        """#.utf8)
        let base = try VaultArchive.seal(raw, password: "fixture")
        var local = Shelf(), app = Profile(), script = Snippet(), command = Snippet()
        app.sourceID = "h"
        app.host.address = "app.invalid"
        app.group = "Team"
        local.profiles = [app]
        local.groups = ["Team"]
        script.sourceID = "s"
        script.name = "片段"
        script.command = "nct.log('test')"
        command.sourceID = "c"
        command.name = "片段"
        command.command = "date"
        local.snippets = [script, command]
        let migrated = try SyncPlan.prepare(local: local, baseline: base, remote: base, password: "fixture", device: "ios")
        XCTAssertTrue(migrated.changed)
        XCTAssertNil(migrated.upload)
        XCTAssertEqual(migrated.shelf.desktopScripts.map(\.id), ["s"])
        XCTAssertEqual(migrated.shelf.snippets.map(\.group), ["Dates"])
        XCTAssertEqual(migrated.shelf.profiles[0].id, app.id)
        XCTAssertEqual(migrated.shelf.profiles[0].host.user, "ops")
        XCTAssertEqual(migrated.shelf.profiles[0].host.port, 2222)
        local.profiles[0].pinned = true
        let edited = try SyncPlan.prepare(local: local, baseline: base, remote: base, password: "fixture", device: "ios")
        XCTAssertTrue(edited.shelf.profiles[0].pinned)
        let saved = try XCTUnwrap((edited.shelf.snapshot()["hosts"] as? [SyncRow])?.first)
        XCTAssertNil(saved["password"])
        XCTAssertNil(saved["port"])
    }
}
