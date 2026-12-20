import Foundation
import Security
import NetcattyCore

struct Profile: Codable, Identifiable {
    var host = NetcattyCore.Host()
    var credential = Credential()
    var id: UUID { host.id }
}

struct AISettings: Codable {
    var endpoint = "https://api.openai.com/v1"
    var model = ""
    var key = ""
}

enum Vault {
    struct Failure: LocalizedError {
        let status: OSStatus
        var errorDescription: String? { "无法访问本机钥匙串（\(status)），请解锁后重试。" }
    }

    private static func query(_ name: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "app.netcatty.ios",
         kSecAttrAccount as String: name]
    }

    static func read<T: Decodable>(_ name: String) throws -> T? {
        var lookup = query(name)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    static func save<T: Encodable>(_ value: T, as name: String, replace: Bool = true) throws {
        let base = query(name)
        let attrs: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(value),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var status = SecItemAdd(base.merging(attrs) { _, new in new } as CFDictionary, nil)
        if status == errSecDuplicateItem && replace {
            status = SecItemUpdate(base as CFDictionary, attrs as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    static func forgetKey(_ host: NetcattyCore.Host) throws {
        let status = SecItemDelete(query("host:" + host.endpoint) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
