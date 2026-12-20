import Foundation

// Patch only the materialized collections edited by iOS. Never flatten an existing
// desktop replica to v1. A diverged vector or unresolved register needs desktop reconciliation.
struct ReplicaEditor {
    private var envelope: SyncRow
    private var state: SyncRow
    private var vector: [String: Int]
    private var origins: [String: [String: String]]
    private var wall: Int
    private var logical: Int
    private let device: String
    private let now: Int

    init(root: SyncRow, previous: SyncRow, device: String, now: Int) throws {
        guard let envelope = root["convergentSync"] as? SyncRow, envelope["schemaVersion"] as? Int == 2,
              envelope["encoding"] as? String == "materialized-winner-v1",
              let state = envelope["state"] as? SyncRow,
              let vector = state["vector"] as? [String: Int],
              let origins = state["dotOrigins"] as? [String: [String: String]],
              let clock = state["hlc"] as? [String: Int],
              let wall = clock["wallTime"], wall >= 0, let logical = clock["logical"], logical >= 0,
              state["collections"] is SyncRow, state["stringCollections"] is SyncRow, state["settings"] is SyncRow
        else { throw SyncFailure.invalid }
        if let old = previous["convergentSync"] as? SyncRow, let prior = old["state"] as? SyncRow {
            guard let previousVector = prior["vector"] as? [String: Int],
                  let history = prior["dotOrigins"] as? [String: [String: String]] else { throw SyncFailure.invalid }
            for (id, counter) in previousVector {
                guard counter <= vector[id] ?? 0 else { throw SyncFailure.reverted }
                for (key, path) in history[id] ?? [:] where origins[id]?[key] != path { throw SyncFailure.reverted }
            }
        }
        self.envelope = envelope
        self.state = state
        self.vector = vector
        self.origins = origins
        self.wall = wall
        self.logical = logical
        self.device = device
        self.now = now
    }

    private func identity(_ path: [String]) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: path, options: .withoutEscapingSlashes), as: UTF8.self)
    }

    private func candidate(_ register: Any?, _ path: [String]) throws -> SyncRow {
        guard let reg = register as? SyncRow, let values = reg["candidates"] as? [SyncRow],
              let value = values.first, values.count == 1,
              let dot = value["dot"] as? SyncRow, let context = value["context"] as? [SyncRow],
              let clock = value["hlc"] as? [String: Int], let time = clock["wallTime"],
              let tick = clock["logical"], time >= 0, tick >= 0,
              time < wall || (time == wall && tick <= logical) else { throw SyncFailure.reverted }
        var seen = Set<String>()
        let key = try identity(path)
        for item in context + [dot] {
            guard let id = item["deviceId"] as? String, !id.isEmpty, let n = item["counter"] as? Int,
                  n > 0, n <= vector[id] ?? 0, origins[id]?[String(n)] == key,
                  seen.insert("\(id):\(n)").inserted else { throw SyncFailure.invalid }
        }
        return value
    }

    private mutating func write(_ register: Any?, _ path: [String], _ value: Any?) throws -> SyncRow {
        var context: [SyncRow] = []
        if register != nil {
            let old = try candidate(register, path)
            guard let dots = old["context"] as? [SyncRow], let dot = old["dot"] as? SyncRow else { throw SyncFailure.invalid }
            context = dots + [dot]
        }
        let counter = vector[device] ?? 0
        guard counter >= 0, counter < Int.max, logical < Int.max,
              origins[device]?[String(counter + 1)] == nil else { throw SyncFailure.invalid }
        vector[device] = counter + 1
        origins[device, default: [:]][String(counter + 1)] = try identity(path)
        if now > wall { wall = now; logical = 0 } else { logical += 1 }
        var item: SyncRow = ["dot": ["deviceId": device, "counter": counter + 1] as SyncRow,
                             "context": context, "hlc": ["wallTime": wall, "logical": logical]]
        if let value { item["value"] = value } else { item["tombstone"] = true }
        return ["candidates": [item]]
    }

    mutating func apply(from source: SyncRow, to destination: SyncRow) throws -> SyncRow {
        for name in ["hosts", "keys", "proxyProfiles", "snippets", "customGroups"] {
            let strings = name == "customGroups"
            let domain = strings ? "stringCollections" : "collections"
            let key = strings ? "entries" : "entities"
            let prefix = strings ? "string-entry" : "entity"
            var collections = state[domain] as? SyncRow ?? [:]
            var collection = collections[name] as? SyncRow ?? [:]
            var entries = collection[key] as? [String: SyncRow] ?? [:]
            guard collections[name] == nil || collection[key] is [String: SyncRow] else { throw SyncFailure.invalid }
            let before = try SyncTable(source, name), after = try SyncTable(destination, name)
            let positions = Dictionary(uniqueKeysWithValues: after.order.enumerated().map { ($1, $0) })
            let moved = before.order != after.order
            for id in Set(entries.keys).union(before.order).union(after.order).sorted() {
                let old = before.rows[id], next = after.rows[id]
                let presence = [prefix + "-presence", name, id]
                let position = [prefix + "-position", name, id]
                var entry = entries[id] ?? [:]
                if entries[id] != nil {
                    let present = try candidate(entry["presence"], presence)
                    guard (present["tombstone"] as? Bool != true) == (old != nil) else { throw SyncFailure.invalid }
                    if entry["position"] != nil { _ = try candidate(entry["position"], position) }
                } else if old != nil { throw SyncFailure.invalid }
                let changed = !sameJSON(old, next)
                if !strings {
                    var fields = entry["fields"] as? SyncRow ?? [:]
                    let names = Set(fields.keys).union((old ?? [:]).keys).union((next ?? [:]).keys).subtracting(["id"])
                    for field in names.sorted() {
                        let path = ["entity-field", name, id, field]
                        let original = old?[field]
                        if let reg = fields[field] {
                            let item = try candidate(reg, path)
                            if item["materialized"] as? Bool == true {
                                guard let original, item["value"] == nil else { throw SyncFailure.invalid }
                                if next == nil {
                                    // Deleted rows no longer supply a snapshot for compact values.
                                    var full = item
                                    full["materialized"] = nil
                                    full["value"] = original
                                    fields[field] = ["candidates": [full]]
                                }
                            } else if old != nil, !sameJSON(item["value"], original) { throw SyncFailure.invalid }
                        } else if original != nil { throw SyncFailure.invalid }
                        if next != nil, !sameJSON(original, next?[field]) || (old == nil && fields[field] != nil) {
                            fields[field] = try write(fields[field], path, next?[field])
                        }
                    }
                    entry["fields"] = fields
                }
                if let index = positions[id], moved || old == nil {
                    entry["position"] = try write(entry["position"], position, index)
                }
                if changed || (moved && next != nil) {
                    entry["presence"] = try write(entry["presence"], presence, next == nil ? nil : true)
                }
                entries[id] = entry
            }
            if !entries.isEmpty {
                collection[key] = entries
                collections[name] = collection
                state[domain] = collections
            }
        }
        state["vector"] = vector
        state["dotOrigins"] = origins
        state["hlc"] = ["wallTime": wall, "logical": logical]
        envelope["state"] = state
        return envelope
    }
}
