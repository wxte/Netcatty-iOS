import Foundation
import CryptoKit
import CommonCrypto

public struct Profile: Codable, Identifiable, Sendable {
    public var host = Host()
    public var credential = Credential()
    public var id: UUID { host.id }
    public var group = ""
    public var tags: [String] = []
    public var pinned = false
    public var sourceID: String?
    public init() {}
    private enum CodingKeys: String, CodingKey { case host, credential, group, tags, pinned, sourceID }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        host = try c.decode(Host.self, forKey: .host)
        credential = try c.decode(Credential.self, forKey: .credential)
        group = try c.decodeIfPresent(String.self, forKey: .group) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        sourceID = try c.decodeIfPresent(String.self, forKey: .sourceID)
    }
}

public struct IdentityFile: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var name = ""
    public var credential = Credential()
    public var sourceID: String?
    public init() {}
}

public struct Snippet: Codable, Identifiable, Sendable {
    public var id = UUID()
    public var name = ""
    public var command = ""
    public var group = ""
    public var sourceID: String?
    public init() {}
}

public enum ArchiveError: LocalizedError {
    case invalid, unsupported, password, noData, missingKey, missingJump, tooLarge
    public var errorDescription: String? {
        switch self {
        case .invalid: return "无法读取保险库，请选择 Netcatty 导出的 JSON。"
        case .unsupported: return "该备份的加密格式或版本暂不支持。"
        case .password: return "请检查备份密码和文件完整性。"
        case .noData: return "没有可导入的记录。"
        case .missingKey: return "主机未配置凭据，或关联的密钥已不存在，请先编辑。"
        case .missingJump: return "跳板机已失效，请检查连接设置。"
        case .tooLarge: return "保险库文件超过 16 MB。"
        }
    }
}

public struct Shelf: Codable, Sendable {
    public var profiles: [Profile] = []
    public var keys: [IdentityFile] = []
    public var snippets: [Snippet] = []
    public var groups: [String] = []
    public init() {}

    public func resolved(_ profile: Profile) throws -> Profile {
        if profile.host.transport == .telnet { return profile }
        var profile = profile
        if let id = profile.host.identityID {
            guard let identity = keys.first(where: { $0.id == id }) else { throw ArchiveError.missingKey }
            profile.credential = identity.credential
        }
        guard profile.host.login == .password || !profile.credential.secret.isEmpty else { throw ArchiveError.missingKey }
        return profile
    }

    public func gateway(_ host: Host) throws -> Profile? {
        guard let id = host.jumpID else { return nil }
        guard let target = profiles.first(where: { $0.id == id }), target.host.transport == .ssh,
              target.host.jumpID == nil, id != host.id else {
            throw ArchiveError.missingJump
        }
        let gateway = try resolved(target)
        guard !gateway.credential.secret.isEmpty else { throw ArchiveError.missingKey }
        return gateway
    }

    public var total: Int { profiles.count + keys.count + snippets.count }
    public var summary: String { "\(profiles.count) 台主机 · \(keys.count) 个密钥 · \(snippets.count) 个片段" }

    // Keep existing records. Resolve references via imported IDs only, never by label.
    public func importing(_ data: Data, password: String = "") throws -> ImportResult {
        typealias Row = [String: Any]
        guard data.count <= 16_777_216 else { throw ArchiveError.tooLarge }
        let plain = try VaultArchive.open(data, password: password)
        guard let root = try JSONSerialization.jsonObject(with: plain) as? Row,
              root["hosts"] is [Row] || root["snippets"] is [Row] || root["keys"] is [Row] else {
            throw ArchiveError.invalid
        }
        var next = self, skipped = 0
        var hostMapping = [String: UUID](), keyMapping = [String: UUID]()
        var pending: [(Profile, String?)] = []
        func text(_ field: Any?) -> String { field as? String ?? "" }
        func identifier(_ entry: Row) -> String { text(entry["id"]) }
        for source in root["keys"] as? [Row] ?? [] {
            let id = identifier(source)
            let value = text(source["privateKey"])
            guard !value.isEmpty, !id.isEmpty, keyMapping[id] == nil else { skipped += 1; continue }
            if let existing = next.keys.first(where: { $0.credential.secret == value }) {
                keyMapping[id] = existing.id
                skipped += 1
            } else {
                var entry = IdentityFile()
                entry.sourceID = id
                entry.name = text(source["label"])
                if entry.name.isEmpty { entry.name = "SSH Key" }
                entry.credential = Credential(secret: value, passphrase: text(source["passphrase"]))
                next.keys.append(entry)
                keyMapping[id] = entry.id
            }
        }
        let proxies = root["proxyProfiles"] as? [Row] ?? []
        for source in root["hosts"] as? [Row] ?? [] {
            let id = identifier(source)
            var p = Profile()
            p.host.address = text(source["hostname"]).trimmingCharacters(in: .whitespacesAndNewlines)
            p.host.label = text(source["label"])
            p.host.user = text(source["username"])
            if let port = source["port"] { p.host.port = (port as? Int) ?? Int(text(port)) ?? 0 }
            let chain = (source["hostChain"] as? Row)?["hostIds"] as? [String] ?? []
            let proto = text(source["protocol"]).lowercased()
            if proto == "telnet" {
                p.host.transport = .telnet
                if source["port"] == nil { p.host.port = 23 }
            }
            let proxyID = text(source["proxyProfileId"])
            let config: Any?
            if proxyID.isEmpty {
                config = source["proxyConfig"]
            } else {
                let matches = proxies.filter { identifier($0) == proxyID }
                guard matches.count == 1, let data = matches.first?["config"] as? Row else { skipped += 1; continue }
                config = data
            }
            if let config, !(config is NSNull) {
                guard let fields = config as? Row, let kind = ProxySettings.Kind(rawValue: text(fields["type"])),
                      chain.isEmpty else { skipped += 1; continue }
                var relay = ProxySettings()
                relay.type = kind
                relay.host = text(fields["host"])
                relay.port = fields["port"] as? Int ?? 0
                relay.username = text(fields["username"])
                relay.password = text(fields["password"])
                p.host.proxy = relay
            }
            if let variables = source["environmentVariables"] as? [Row], !variables.isEmpty {
                var env = [String: String]()
                for item in variables { env[text(item["name"])] = text(item["value"]) }
                p.host.environment = env
            }
            guard (proto.isEmpty || proto == "ssh" || proto == "telnet"), p.host.isValid, chain.count <= 1,
                  p.host.transport == .ssh || chain.isEmpty,
                  id.isEmpty || hostMapping[id] == nil else { skipped += 1; continue }
            let identity = text(source["identityFileId"])
            if p.host.transport == .telnet {
                p.credential = Credential()
            } else if text(source["authMethod"]) != "password", !identity.isEmpty || text(source["authMethod"]) == "key" {
                guard let mapped = keyMapping[identity] else { skipped += 1; continue }
                p.host.login = .ed25519
                p.host.identityID = mapped
            } else { p.credential = Credential(secret: text(source["password"])) }
            p.host.startup = text(source["startupCommand"])
            if let seconds = (source["sshTcpConnectTimeoutSeconds"] ?? source["connectTimeout"]) as? Int { p.host.timeout = seconds }
            if let seconds = (source["keepaliveInterval"] ?? source["keepAliveInterval"]) as? Int { p.host.keepAlive = seconds }
            if let seconds = source["sshAuthReadyTimeoutSeconds"] as? Int { p.host.authTimeout = seconds }
            p.group = text(source["group"])
            p.tags = source["tags"] as? [String] ?? []
            p.pinned = source["pinned"] as? Bool ?? false
            p.sourceID = id.isEmpty ? nil : id
            if let existing = (next.profiles + pending.map(\.0)).first(where: {
                $0.host.transport == p.host.transport && $0.host.endpoint == p.host.endpoint &&
                $0.host.user == p.host.user && $0.host.name == p.host.name
            }) {
                // Do not redirect a new connection through a different pre-existing route.
                if !id.isEmpty && existing.sourceID == id { hostMapping[id] = existing.id }
                skipped += 1
                continue
            }
            if !id.isEmpty { hostMapping[id] = p.id }
            pending.append((p, chain.first))
        }
        for (var p, hop) in pending {
            if let hop {
                guard let target = hostMapping[hop], target != p.id,
                      pending.contains(where: { $0.0.id == target && $0.1 == nil && $0.0.host.transport == .ssh }) ||
                        profiles.contains(where: { $0.id == target && $0.host.jumpID == nil && $0.host.transport == .ssh }) else {
                    skipped += 1
                    continue
                }
                p.host.jumpID = target
            }
            next.profiles.append(p)
        }
        for source in root["snippets"] as? [Row] ?? [] {
            let command = text(source["command"]), name = text(source["label"])
            guard !command.isEmpty, !next.snippets.contains(where: { $0.command == command && $0.name == name })
            else { skipped += 1; continue }
            var item = Snippet()
            item.name = name.isEmpty ? "片段" : name
            item.command = command
            item.group = text(source["group"])
            item.sourceID = source["id"] as? String
            next.snippets.append(item)
        }
        next.groups = Array(Set(groups + (root["customGroups"] as? [String] ?? []) + next.profiles.map(\.group)))
            .filter { !$0.isEmpty }.sorted()
        return ImportResult(shelf: next, added: next.total - total, skipped: skipped)
    }

    public func archive(password: String) throws -> Data {
        typealias Row = [String: Any]
        guard !password.isEmpty else { throw ArchiveError.password }
        func keyRow(_ id: UUID, _ label: String, _ credential: Credential) -> Row {
            ["id": id.uuidString, "label": label, "privateKey": credential.secret, "passphrase": credential.passphrase]
        }
        var keyRows: [Row] = keys.map { keyRow($0.id, $0.name, $0.credential) }
        let hostRows: [Row] = profiles.map { p in
            let host = p.host
            var row: Row = ["id": host.id.uuidString, "label": host.label, "hostname": host.address,
                            "username": host.user, "port": host.port, "protocol": host.transport.rawValue,
                            "pinned": p.pinned, "group": p.group, "tags": p.tags,
                            "startupCommand": host.startup, "keepaliveInterval": host.keepAlive,
                            "keepaliveOverride": true, "sshTcpConnectTimeoutSeconds": host.timeout,
                            "sshAuthReadyTimeoutSeconds": host.authTimeout]
            if let proxy = host.proxy {
                row["proxyConfig"] = ["type": proxy.type.rawValue, "host": proxy.host, "port": proxy.port,
                                      "username": proxy.username, "password": proxy.password] as Row
            }
            if let environment = host.environment {
                row["environmentVariables"] = environment.sorted { $0.key < $1.key }.map { ["name": $0.key, "value": $0.value] }
            }
            if let jump = host.jumpID { row["hostChain"] = ["hostIds": [jump.uuidString]] }
            if host.login == .password {
                row["authMethod"] = "password"
                row["password"] = p.credential.secret
            } else {
                let identity = host.identityID ?? host.id
                if host.identityID == nil { keyRows.append(keyRow(identity, host.name, p.credential)) }
                row["identityFileId"] = identity.uuidString
                row["authMethod"] = "key"
            }
            return row
        }
        let commands: [Row] = snippets.map { ["id": $0.id.uuidString, "command": $0.command,
                                               "label": $0.name, "group": $0.group, "noAutoRun": true] }
        let raw = try JSONSerialization.data(withJSONObject: ["hosts": hostRows, "keys": keyRows,
                                                              "snippets": commands, "customGroups": groups] as Row)
        return try VaultArchive.seal(raw, password: password)
    }
}

public struct ImportResult: Sendable {
    public let shelf: Shelf
    public let added: Int
    public let skipped: Int
}

private enum VaultArchive {
    static func derive(_ password: String, salt: Data, rounds: Int) throws -> SymmetricKey {
        guard !password.isEmpty else { throw ArchiveError.password }
        guard salt.count == 32, (100_000...2_000_000).contains(rounds) else { throw ArchiveError.unsupported }
        var result = [UInt8](repeating: 0, count: 32)
        let status = password.withCString { chars in
            salt.withUnsafeBytes { bytes in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), chars, password.utf8.count,
                    bytes.bindMemory(to: UInt8.self).baseAddress!, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(rounds), &result, 32)
            }
        }
        guard status == kCCSuccess else { throw ArchiveError.password }
        return SymmetricKey(data: result)
    }

    static func open(_ data: Data, password: String) throws -> Data {
        guard let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ArchiveError.invalid }
        guard let payload = envelope["payload"] as? String else { return data }
        guard let meta = envelope["meta"] as? [String: Any], meta["algorithm"] as? String == "AES-256-GCM",
              meta["kdf"] as? String == "PBKDF2", let iterations = meta["kdfIterations"] as? Int,
              let saltText = meta["salt"] as? String, let salt = Data(base64Encoded: saltText),
              let nonce = meta["iv"] as? String, let iv = Data(base64Encoded: nonce), iv.count == 12,
              let ciphertext = Data(base64Encoded: payload), ciphertext.count >= 16 else { throw ArchiveError.unsupported }
        let key = try derive(password, salt: salt, rounds: iterations)
        let box = try AES.GCM.SealedBox(combined: iv + ciphertext)
        do { return try AES.GCM.open(box, using: key) }
        catch { throw ArchiveError.password }
    }

    static func seal(_ raw: Data, password: String) throws -> Data {
        let salt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        let key = try derive(password, salt: salt, rounds: 600_000)
        let box = try AES.GCM.seal(raw, using: key)
        let meta: [String: Any] = [
            "version": 1, "updatedAt": Int(Date().timeIntervalSince1970 * 1000),
            "deviceId": UUID().uuidString, "deviceName": "Netcatty iOS", "appVersion": "0.2.0",
            "algorithm": "AES-256-GCM", "kdf": "PBKDF2", "kdfIterations": 600_000,
            "salt": salt.base64EncodedString(), "iv": Data(box.nonce).base64EncodedString()
        ]
        let result = try JSONSerialization.data(withJSONObject: ["meta": meta, "payload": (box.ciphertext + box.tag).base64EncodedString()])
        guard result.count <= 16_777_216 else { throw ArchiveError.tooLarge }
        return result
    }
}
