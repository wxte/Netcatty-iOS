import Foundation

/// Read-only metadata, without login secrets or executable script contents.
public struct DesktopIdentity: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let username: String
    public let authMethod: String
}

public struct DesktopScript: Identifiable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let group: String
    public let language: String
}

extension Shelf {
    public var identities: [DesktopIdentity] {
        desktop?.rows("identities").compactMap {
            guard let id = $0["id"] as? String else { return nil }
            return DesktopIdentity(id: id, name: $0["label"] as? String ?? id,
                                   username: $0["username"] as? String ?? "",
                                   authMethod: $0["authMethod"] as? String ?? "")
        } ?? []
    }

    public var desktopScripts: [DesktopScript] {
        desktop?.rows("snippets").compactMap {
            guard $0["kind"] as? String == "script", let id = $0["id"] as? String else { return nil }
            return DesktopScript(id: id, name: $0["label"] as? String ?? "脚本",
                                 group: $0["package"] as? String ?? $0["group"] as? String ?? "",
                                 language: $0["language"] as? String ?? "javascript")
        } ?? []
    }

    public var preservedCount: Int { desktop?.count ?? 0 }

    func snapshot(portable: Bool = false) -> SyncRow {
        let native = nativeSnapshot()
        return desktop?.restoring(native, portable: portable) ?? native
    }
}

/// Interpret only the connection fields supported by the native transport.
/// A missing link must never silently select direct networking or different credentials.
struct DesktopDefaults {
    private let identities: [String: SyncRow]
    private let groups: [String: SyncRow]
    private let defaultProxy: String?
    private static let manual = ["username", "password", "savePassword", "authMethod", "identityFileId", "identityFilePaths"]
    private static let login = manual + ["identityId"]
    private static let route = ["proxyProfileId", "proxyConfig", "directProxy"]
    private static let other = ["port", "protocol", "hostChain", "environmentVariables", "startupCommand"]

    init(_ root: SyncRow) throws {
        identities = try SyncTable(root, "identities").rows
        groups = try SyncTable(root, "groupConfigs").rows
        defaultProxy = (root["settings"] as? SyncRow)?["defaultProxyProfileId"] as? String
    }

    private func defaults(for path: String) -> SyncRow {
        var result = SyncRow(), prefix = ""
        for part in path.split(separator: "/") {
            prefix = prefix.isEmpty ? String(part) : prefix + "/" + part
            guard let group = groups[prefix] else { continue }
            if group["identityId"] != nil || (result["identityId"] != nil && Self.manual.contains { group[$0] != nil }) {
                for key in Self.login { result[key] = nil }
            }
            if group["directProxy"] as? Bool == true || group["proxyConfig"] != nil || group["proxyProfileId"] != nil {
                for key in Self.route { result[key] = nil }
            }
            for key in Self.login + Self.route + Self.other where group[key] != nil {
                result[key] = group[key]
            }
        }
        return result
    }

    func host(_ source: SyncRow) -> SyncRow? {
        var host = source
        let group = defaults(for: source["group"] as? String ?? "")
        for key in ["protocol", "identityId", "identityFileId", "proxyProfileId", "authMethod"] {
            if let value = source[key] ?? group[key], !(value is String || value is NSNull) { return nil }
        }
        if let legacy = source["proxy"] as? String, !legacy.isEmpty,
           source["proxyConfig"] == nil, source["proxyProfileId"] == nil,
           source["directProxy"] as? Bool != true { return nil }
        let user = source["username"] as? String ?? ""
        let manual = (!user.isEmpty && user != "root") || source["password"] != nil ||
            source["savePassword"] as? Bool == false || source["identityFileId"] != nil ||
            (source["authPolicyVersion"] as? Int == 1 && source["authMethod"] != nil) ||
            !(source["identityFilePaths"] as? [String] ?? []).isEmpty
        let explicit = !(source["identityId"] as? String ?? "").isEmpty
        let groupIdentity = !(group["identityId"] as? String ?? "").isEmpty
        let inheritLogin = !explicit && !(groupIdentity && (manual || source["identityId"] != nil))
        let inheritProxy = source["directProxy"] as? Bool != true && source["proxyProfileId"] == nil && source["proxyConfig"] == nil
        for key in Self.other + (inheritLogin ? Self.login : []) + (inheritProxy ? Self.route : []) {
            if key == "password" && source["savePassword"] as? Bool == false { continue }
            if host[key] == nil || host[key] is NSNull || (key != "identityId" && host[key] as? String == "") {
                host[key] = group[key]
            }
        }
        if host["directProxy"] as? Bool == true {
            host["proxyConfig"] = nil
            host["proxyProfileId"] = nil
        } else if host["proxyProfileId"] == nil && host["proxyConfig"] == nil, let defaultProxy, !defaultProxy.isEmpty {
            host["proxyProfileId"] = defaultProxy
        }
        if (host["protocol"] as? String)?.lowercased() == "telnet" { return host }
        if let id = host["identityId"] as? String, !id.isEmpty {
            guard let identity = identities[id], let username = identity["username"] as? String,
                  !username.isEmpty, let method = identity["authMethod"] as? String else { return nil }
            host["username"] = username
            host["authMethod"] = method
            host["identityFileId"] = nil
            host["password"] = nil
            switch method {
            case "password": host["password"] = identity["password"]
            case "key": host["identityFileId"] = identity["keyId"]
            default: return nil
            }
        } else if host["savePassword"] as? Bool == false {
            host["password"] = nil
        }
        guard ["", "auto", "password", "key"].contains(host["authMethod"] as? String ?? ""),
              (host["password"] as? String)?.hasPrefix("enc:v1:") != true else { return nil }
        return host
    }

    func proxy(_ fields: SyncRow) -> ProxySettings? {
        guard let kind = ProxySettings.Kind(rawValue: fields["type"] as? String ?? "") else { return nil }
        if let id = fields["identityId"], !(id is String || id is NSNull) { return nil }
        var relay = ProxySettings()
        relay.type = kind
        relay.host = fields["host"] as? String ?? ""
        relay.port = fields["port"] as? Int ?? 0
        if let id = fields["identityId"] as? String, !id.isEmpty {
            guard let identity = identities[id], let user = identity["username"] as? String, !user.isEmpty,
                  let password = identity["password"] as? String, !password.isEmpty else { return nil }
            relay.username = user
            relay.password = password
        } else {
            relay.username = fields["username"] as? String ?? ""
            relay.password = fields["password"] as? String ?? ""
        }
        return relay.valid && !relay.password.hasPrefix("enc:v1:") ? relay : nil
    }

    // Device settings are not part of a manual backup. Pin only a route actually
    // selected by the global setting, leaving per-group and explicit routes intact.
    func portableHost(_ source: SyncRow) -> SyncRow {
        guard let defaultProxy, !defaultProxy.isEmpty,
              source["proxyProfileId"] == nil, source["proxyConfig"] == nil,
              source["directProxy"] as? Bool != true else { return source }
        let group = defaults(for: source["group"] as? String ?? "")
        guard group["proxyProfileId"] == nil, group["proxyConfig"] == nil,
              group["directProxy"] as? Bool != true else { return source }
        var result = source
        result["proxyProfileId"] = defaultProxy
        return result
    }
}

/// Only keep the difference between desktop fields and the native editor's projection.
/// Unchanged inherited fields must remain absent, particularly passwords and proxy credentials.
/// These fragments are stored inside the Keychain shelf and its encrypted backups.
struct DesktopVault: Codable, Sendable {
    static let nativeTables = ["hosts", "keys", "proxyProfiles", "snippets"]
    private let extra: Data
    private let fields: Data
    private let positions: [String: [String: Int]]
    private let globalRoutes: [String: String]?
    let count: Int

    private var opaque: SyncRow { (try? JSONSerialization.jsonObject(with: extra) as? SyncRow) ?? [:] }
    func rows(_ name: String) -> [SyncRow] { opaque[name] as? [SyncRow] ?? [] }

    /// Recreate what the older native editor could see before applying local edits
    /// to a desktop checkpoint. Its empty defaults were not explicit overrides.
    func upgrading(_ local: SyncRow, checkpoint: SyncRow, current: SyncRow) throws -> SyncRow {
        var legacy = checkpoint
        for key in ["groupConfigs", "settings", "identities"] { legacy[key] = nil }
        for name in ["hosts", "proxyProfiles", "snippets"] {
            legacy[name] = (checkpoint[name] as? [SyncRow] ?? []).map { record in
                var row = record
                if name == "hosts" { row["identityId"] = nil }
                if name == "snippets" { row["package"] = nil }
                let key = name == "hosts" ? "proxyConfig" : "config"
                if var config = row[key] as? SyncRow {
                    config["identityId"] = nil
                    row[key] = config
                }
                return row
            }
        }
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let previous = try Shelf().importing(data, password: "", syncing: true).shelf.nativeSnapshot()
        var upgraded = local
        for name in Self.nativeTables {
            let old = try SyncTable(previous, name), next = try SyncTable(current, name)
            let held = Set(rows(name).compactMap { $0["id"] as? String })
            var edits = try SyncTable(local, name)
            for id in next.order {
                guard let projection = next.rows[id] else { continue }
                if let before = old.rows[id], var row = edits.rows[id] {
                    for key in Set(before.keys).union(projection.keys) where sameJSON(row[key], before[key]) {
                        row[key] = projection[key]
                    }
                    edits.rows[id] = row
                } else if old.rows[id] == nil && edits.rows[id] == nil {
                    // The previous native version could not represent this record.
                    edits.rows[id] = projection
                    edits.order.append(id)
                }
            }
            upgraded[name] = edits.order.filter { !held.contains($0) }.compactMap { edits.rows[$0] }
        }
        let oldGroups = Set(previous["customGroups"] as? [String] ?? [])
        var groups = local["customGroups"] as? [String] ?? []
        for name in current["customGroups"] as? [String] ?? [] where !oldGroups.contains(name) && !groups.contains(name) {
            groups.append(name)
        }
        upgraded["customGroups"] = groups
        return restoring(upgraded)
    }

    init(source: SyncRow, native: SyncRow, prior: SyncRow) throws {
        // Never copy another account's settings, sync history or chat state into the local vault.
        // Only explicitly supported vault tables are eligible for manual import.
        var extra = SyncRow()
        // A sync checkpoint retains the desktop settings table, but an offline
        // backup does not. Remember which host IDs depend on its default proxy.
        let defaults = try DesktopDefaults(source)
        var globalRoutes: [String: String] = [:]
        for row in source["hosts"] as? [SyncRow] ?? [] {
            guard row["proxyProfileId"] == nil, let id = row["id"] as? String,
                  let route = defaults.portableHost(row)["proxyProfileId"] as? String else { continue }
            globalRoutes[id] = route
        }
        self.globalRoutes = globalRoutes.isEmpty ? nil : globalRoutes
        var fields = SyncRow(), positions = [String: [String: Int]]()
        var count = 0
        for name in Self.nativeTables + ["identities", "groupConfigs", "notes"] {
            let key = name == "groupConfigs" ? "path" : "id"
            let byID = Dictionary((native[name] as? [SyncRow] ?? []).compactMap { row in
                (row[key] as? String).map { ($0, row) }
            }, uniquingKeysWith: { first, _ in first })
            var patches = [String: SyncRow](), held = [SyncRow](), seen = Set<String>()
            let all = (prior[name] as? [SyncRow] ?? []) + (source[name] as? [SyncRow] ?? [])
            for (index, row) in all.enumerated() {
                guard let id = row[key] as? String, !id.isEmpty, seen.insert(id).inserted else { continue }
                guard let projected = byID[id] else {
                    held.append(row)
                    positions[name, default: [:]][id] = index
                    continue
                }
                var different = Set(row.keys).union(projected.keys).filter { !sameJSON(row[$0], projected[$0]) }
                guard !different.isEmpty else { continue }
                if name == "hosts" {
                    different.formUnion(Self.login)
                    different.formUnion(Self.proxy)
                    different.insert("hostChain")
                    different.insert("group")
                }
                patches[id] = ["source": row.filter { different.contains($0.key) },
                               "native": projected.filter { different.contains($0.key) }]
            }
            if !patches.isEmpty { fields[name] = patches }
            count += held.count
            if !held.isEmpty { extra[name] = held } else { extra[name] = nil }
        }
        let packages = (prior["snippetPackages"] as? [String] ?? []) + (source["snippetPackages"] as? [String] ?? [])
        var seen = Set<String>()
        extra["snippetPackages"] = packages.filter { seen.insert($0).inserted }
        self.fields = try JSONSerialization.data(withJSONObject: fields)
        self.extra = try JSONSerialization.data(withJSONObject: extra)
        self.positions = positions
        self.count = count
    }

    private static let login: Set<String> = ["username", "password", "authMethod", "identityFileId",
                                              "identityId", "hostname", "port", "protocol"]
    private static let proxy: Set<String> = ["proxyProfileId", "proxyConfig", "directProxy"]

    private func restore(_ row: SyncRow, patch: SyncRow, table: String, defaults: DesktopDefaults?) -> SyncRow {
        guard let before = patch["native"] as? SyncRow, let source = patch["source"] as? SyncRow else { return row }
        var result = row
        for key in Set(source.keys).union(before.keys) where sameJSON(row[key], before[key]) {
            result[key] = source[key]
        }
        guard table == "hosts" else { return result }
        let moved = !sameJSON(row["group"], before["group"])
        let inherited = moved ? defaults?.host(source) : nil
        if moved {
            // Group changes in the native editor are organizational. Do not lose
            // a required route, or silently adopt credentials from another group.
            result["hostChain"] = row["hostChain"] ?? ["hostIds": [String]()]
            result["port"] = row["port"]
            result["protocol"] = row["protocol"]
            result["proxyProfileId"] = row["proxyProfileId"]
            result["proxyConfig"] = inherited?["proxyConfig"]
            if row["proxyConfig"] == nil && row["proxyProfileId"] == nil { result["directProxy"] = true }
        }
        let changedLogin = Self.login.contains(where: { !sameJSON(row[$0], before[$0]) })
        if moved && !changedLogin, let id = inherited?["identityId"] as? String, !id.isEmpty {
            result["identityId"] = id
        } else if changedLogin || moved {
            // A changed login must not fall back to a previously selected desktop identity.
            result["identityId"] = ""
            result["username"] = row["username"]
            result["authMethod"] = row["authMethod"]
            result["identityFileId"] = row["identityFileId"]
            if !sameJSON(row["password"], before["password"]) {
                result["savePassword"] = !(row["password"] as? String ?? "").isEmpty
            } else if source["password"] == nil {
                result["savePassword"] = false
                result["password"] = nil
            }
        }
        if Self.proxy.contains(where: { !sameJSON(row[$0], before[$0]) }) {
            result["proxyProfileId"] = row["proxyProfileId"]
            result["proxyConfig"] = row["proxyConfig"]
            result["directProxy"] = row["proxyProfileId"] == nil && row["proxyConfig"] == nil ? true : nil
        }
        if before["hostChain"] != nil && row["hostChain"] == nil {
            result["hostChain"] = ["hostIds": [String]()]
        }
        return result
    }

    func restoring(_ native: SyncRow, portable: Bool = false) -> SyncRow {
        let extra = opaque
        let fields = (try? JSONSerialization.jsonObject(with: self.fields) as? [String: [String: SyncRow]]) ?? [:]
        var result = native.merging(extra) { current, _ in current }
        let defaults = try? DesktopDefaults(extra)
        for name in Self.nativeTables + ["notes"] {
            let patches = fields[name] ?? [:]
            var rows = (native[name] as? [SyncRow] ?? []).map { row -> SyncRow in
                guard let id = row["id"] as? String, let patch = patches[id] else { return row }
                return restore(row, patch: patch, table: name, defaults: defaults)
            }
            for held in extra[name] as? [SyncRow] ?? [] {
                guard let id = held["id"] as? String, let offset = positions[name]?[id] else { continue }
                rows.insert(held, at: min(offset, rows.count))
            }
            if portable, name == "hosts", let globalRoutes {
                for index in rows.indices {
                    let row = rows[index]
                    guard let id = row["id"] as? String, let route = globalRoutes[id],
                          row["proxyProfileId"] == nil, row["proxyConfig"] == nil,
                          row["directProxy"] as? Bool != true else { continue }
                    rows[index]["proxyProfileId"] = route
                }
            }
            result[name] = rows
        }
        return result
    }
}
