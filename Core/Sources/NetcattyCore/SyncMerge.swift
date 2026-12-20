import Foundation

public enum SyncFailure: LocalizedError {
    case missing, invalid, reverted, identity, unsafe, conflict(String), changed
    public var errorDescription: String? {
        switch self {
        case .missing: return "之前同步过的文件不可见。请检查路径和权限，未重新创建文件。"
        case .invalid: return "云端保险库格式、加密标记或同步历史无效。已停止同步。"
        case .reverted: return "云端版本倒退或历史不完整。请先在原设备恢复正确的版本。"
        case .identity: return "存在空白或重复的记录 ID，无法安全合并。"
        case .unsafe: return "有主机、密钥或片段无法完整读取，已保留原数据。请检查关联、协议和跳板配置。"
        case .conflict(let field): return "两端的修改有冲突（\(field)）。请选择如何处理冲突后重试。"
        case .changed: return "同步期间本机数据有变化，保留了本机修改，将重新合并。"
        }
    }
}

typealias SyncRow = [String: Any]

func sameJSON(_ a: Any?, _ b: Any?) -> Bool {
    guard let a, let b else { return a == nil && b == nil }
    return (a as? NSObject)?.isEqual(b) == true
}

// Desktop IDs are opaque strings. Keep the local UUID for existing sessions, keys and jumps.
private extension Shelf {
    func materialize(_ raw: SyncRow) throws -> Shelf {
        var projection = raw
        if let hosts = raw["hosts"] as? [SyncRow] {
            projection["hosts"] = hosts.filter {
                let proto = ($0["protocol"] as? String ?? "").lowercased()
                return proto.isEmpty || proto == "ssh" || proto == "telnet"
            }
        }
        let data = try JSONSerialization.data(withJSONObject: projection)
        let result = try Shelf().importing(data, password: "", syncing: true)
        guard result.skipped == 0 else { throw SyncFailure.unsafe }
        var shelf = result.shelf
        var hostMap = [UUID: UUID](), keyMap = [UUID: UUID]()
        let hostsByID = Dictionary(profiles.map { ($0.sourceID ?? $0.id.uuidString, $0.id) }, uniquingKeysWith: { a, _ in a })
        let keysByID = Dictionary(keys.map { ($0.sourceID ?? $0.id.uuidString, $0.id) }, uniquingKeysWith: { a, _ in a })
        let snippetsByID = Dictionary(snippets.map { ($0.sourceID ?? $0.id.uuidString, $0.id) }, uniquingKeysWith: { a, _ in a })
        for key in shelf.keys { keyMap[key.id] = keysByID[key.sourceID ?? ""] ?? key.id }
        for host in shelf.profiles { hostMap[host.id] = hostsByID[host.sourceID ?? ""] ?? host.id }
        for i in shelf.keys.indices {
            let k = shelf.keys[i]
            shelf.keys[i].id = keyMap[k.id] ?? k.id
        }
        for i in shelf.profiles.indices {
            var h = shelf.profiles[i].host
            h.id = hostMap[h.id] ?? h.id
            h.identityID = h.identityID.flatMap { keyMap[$0] }
            h.jumpIDs = h.jumpIDs.compactMap { hostMap[$0] }
            // Avoid invalidating a running session when only the presence of default fields changed.
            if let original = profiles.first(where: { $0.id == h.id })?.host,
               original.transport == h.transport, original.address == h.address, original.port == h.port,
               original.user == h.user, original.label == h.label, original.login == h.login,
               original.identityID == h.identityID, original.jumpIDs == h.jumpIDs, original.proxy == h.proxy, original.proxyProfileID == h.proxyProfileID,
               original.environment == h.environment, original.startup == h.startup,
               original.timeout == h.timeout, original.authTimeout == h.authTimeout, original.keepAlive == h.keepAlive {
                h = original
            }
            shelf.profiles[i].host = h
        }
        for i in shelf.snippets.indices {
            if let id = snippetsByID[shelf.snippets[i].sourceID ?? ""] { shelf.snippets[i].id = id }
        }
        return shelf
    }
}

struct SyncTable {
    var rows: [String: SyncRow] = [:]
    var order: [String] = []
    init(_ root: SyncRow, _ name: String) throws {
        guard let value = root[name] else { return }
        let records: [SyncRow]
        if name == "customGroups", let strings = value as? [String] {
            records = strings.map { ["id": $0] }
        } else if name != "customGroups", let items = value as? [SyncRow] { records = items }
        else { throw SyncFailure.invalid }
        for row in records {
            guard let id = row["id"] as? String, !id.isEmpty, rows[id] == nil else { throw SyncFailure.identity }
            rows[id] = row
            order.append(id)
        }
    }
}

private struct CloudDocument {
    let raw: SyncRow
    let version: Int
    let schema: Int
    init(_ file: Data?, _ password: String) throws {
        guard let file else { raw = Shelf().snapshot(); version = 0; schema = 1; return }
        guard file.count <= 16_777_216 else { throw ArchiveError.tooLarge }
        guard let envelope = try JSONSerialization.jsonObject(with: file) as? SyncRow,
              let meta = envelope["meta"] as? SyncRow, envelope["payload"] is String,
              let n = meta["version"] as? Int, (0..<Int.max).contains(n) else { throw SyncFailure.invalid }
        version = n
        schema = (meta["syncSchemaVersion"] ?? 1) as? Int ?? 0
        guard [1,2].contains(schema) else { throw ArchiveError.unsupported }
        let clear = try VaultArchive.open(file, password: password)
        guard let root = try JSONSerialization.jsonObject(with: clear) as? SyncRow,
              root["hosts"] is [SyncRow], root["keys"] is [SyncRow], root["snippets"] is [SyncRow],
              (root["convergentSync"] != nil) == (schema == 2) else { throw SyncFailure.invalid }
        if let info = root["syncMeta"] {
            guard let meta = info as? SyncRow, meta["deletions"] == nil || meta["deletions"] is [SyncRow] else { throw SyncFailure.invalid }
        }
        raw = root
    }
}

public struct SyncPlan: Sendable {
    public enum Resolution: Sendable { case ask, local, remote }
    public let shelf: Shelf
    public let upload: Data?
    public let checkpoint: Data
    public let changed: Bool
    public let version: Int

    public static func prepare(local: Shelf, baseline: Data?, remote: Data?, password: String,
                               device: String, resolve: Resolution = .ask) throws -> SyncPlan {
        guard !password.isEmpty, !device.isEmpty else { throw ArchiveError.password }
        if baseline != nil && remote == nil { throw SyncFailure.missing }
        let incoming = try CloudDocument(remote, password)
        let previous = baseline == remote ? incoming : try CloudDocument(baseline, password)
        guard incoming.schema >= previous.schema, incoming.version >= previous.version else { throw SyncFailure.reverted }
        let base = try local.materialize(previous.raw).snapshot()
        let other = try local.materialize(incoming.raw).snapshot()
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let ours = local.snapshot()
        var out = incoming.raw
        var info = out["syncMeta"] as? SyncRow ?? [:]
        let oldInfo = previous.raw["syncMeta"] as? SyncRow
        let carried = (info["deletions"] as? [SyncRow] ?? []) + (oldInfo?["deletions"] as? [SyncRow] ?? [])
        var deletions = [String: [String: SyncRow]]()
        for d in carried {
            guard let kind = d["entityType"] as? String, let id = d["id"] as? String else { throw SyncFailure.invalid }
            if (deletions[kind]?[id]?["deletedAt"] as? Int ?? -1) < (d["deletedAt"] as? Int ?? 0) {
                deletions[kind, default: [:]][id] = d
            }
        }
        var dirty = remote == nil
        for name in ["proxyProfiles", "keys", "hosts", "snippets", "customGroups"] {
            let b = try SyncTable(base, name), l = try SyncTable(ours, name), r = try SyncTable(other, name)
            let prior = try SyncTable(previous.raw, name)
            var output = try SyncTable(incoming.raw, name)
            let originalOrder = output.order
            let title = ["proxyProfiles":"代理", "hosts":"主机", "keys":"密钥", "snippets":"片段", "customGroups":"分组"][name] ?? name
            for id in Set(b.order + l.order + r.order) {
                let before = b.rows[id], here = l.rows[id], there = r.rows[id]
                if there == nil, output.rows[id] != nil, here != nil || before != nil {
                    // An unsupported desktop entry must remain opaque. Never treat it as deleted.
                    throw SyncFailure.unsafe
                }
                if before != nil, there == nil, deletions[name]?[id] == nil {
                    deletions[name, default: [:]][id] = ["id": id, "entityType": name, "deletedAt": now, "deviceId": device]
                    dirty = true
                }
                if sameJSON(here, before) || sameJSON(here, there) { continue }
                if before == nil, there == nil, deletions[name]?[id] != nil { continue }
                if before == nil, there == nil, baseline == nil, incoming.schema == 2 {
                    // A nonempty legacy device must first establish a trusted replica.
                    throw SyncFailure.reverted
                }
                if let here, let there, let before {
                    var updated = output.rows[id] ?? [:]
                    let fields = Set(here.keys).union(before.keys)
                    let localDiff = fields.filter { !sameJSON(here[$0], before[$0]) }
                    let remoteDiff = Set(there.keys).union(before.keys).filter { !sameJSON(there[$0], before[$0]) }
                    let linked: Set<String> = ["authMethod","identityFileId","password","hostname","port","protocol","username","proxyConfig","proxyProfileId","hostChain","startupCommand","environmentVariables","privateKey","passphrase"]
                    let both = !linked.isDisjoint(with: localDiff) && !linked.isDisjoint(with: remoteDiff)
                    for key in localDiff.union(both ? linked.intersection(remoteDiff) : []) {
                        if sameJSON(here[key], there[key]) { continue }
                        if (both && linked.contains(key)) || remoteDiff.contains(key) {
                            if resolve == .ask { throw SyncFailure.conflict(title) }
                            if resolve == .remote { continue }
                        }
                        updated[key] = here[key]
                        if key == "proxyProfileId", here[key] != nil { updated["proxyConfig"] = nil }
                    }
                    if !sameJSON(updated, output.rows[id]) { output.rows[id] = updated; dirty = true }
                } else {
                    let deletionConflict = here == nil && there != nil && !sameJSON(prior.rows[id], output.rows[id])
                    if !sameJSON(there, before) || deletionConflict {
                        if resolve == .ask { throw SyncFailure.conflict(title) }
                        if resolve == .remote { continue }
                    }
                    if let here {
                        var record = output.rows[id] ?? prior.rows[id] ?? [:]
                        record.merge(here) { _, new in new }
                        if here["proxyConfig"] != nil { record["proxyProfileId"] = nil }
                        output.rows[id] = record
                    } else {
                        output.rows[id] = nil
                        deletions[name, default: [:]][id] = ["id": id, "entityType": name, "deletedAt": now, "deviceId": device]
                    }
                    dirty = true
                }
            }
            let common = Set(b.order).intersection(l.order).intersection(r.order)
            let reordered = l.order.filter(common.contains) != b.order.filter(common.contains)
            let remoteOrder = r.order.filter(common.contains) != b.order.filter(common.contains)
            let localFirst = (reordered && !remoteOrder) || remote == nil || (l.order != b.order && b.order == r.order && !l.order.isEmpty)
            var seen = Set<String>()
            let order = ((localFirst ? l.order : originalOrder) + (localFirst ? originalOrder : l.order))
                .filter { output.rows[$0] != nil && seen.insert($0).inserted }
            for id in order { deletions[name]?[id] = nil }
            if order != originalOrder { dirty = true }
            if name == "customGroups" { out[name] = order }
            else { out[name] = order.compactMap { output.rows[$0] } }
        }
        let records = deletions.keys.sorted().flatMap { name in
            (deletions[name] ?? [:]).sorted { $0.key < $1.key }.map(\.value)
        }
        if !sameJSON(records, info["deletions"] ?? [SyncRow]()) { dirty = true }
        if incoming.schema == 2 {
            var editor = try ReplicaEditor(root: incoming.raw, previous: previous.raw, device: device, now: now)
            out["convergentSync"] = try editor.apply(from: incoming.raw, to: out)
        }
        let merged = try local.materialize(out)
        let upload: Data?
        if dirty {
            info["schemaVersion"] = 1
            info["deviceId"] = device
            info["generatedAt"] = now
            info["deletions"] = records
            info["changeSummary"] = nil
            info["localChanged"] = true
            info["baseSyncedAt"] = previous.raw["syncedAt"]
            out["syncMeta"] = info
            out["syncedAt"] = now
            upload = try VaultArchive.seal(JSONSerialization.data(withJSONObject: out), password: password,
                version: incoming.version + 1, device: device, schema: incoming.schema)
        } else { upload = nil }
        guard let checkpoint = upload ?? remote else { throw SyncFailure.invalid }
        return SyncPlan(shelf: merged, upload: upload, checkpoint: checkpoint,
                        changed: !sameJSON(ours, merged.snapshot()), version: incoming.version + (dirty ? 1 : 0))
    }
}
