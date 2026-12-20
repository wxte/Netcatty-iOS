import Foundation

public struct Host: Identifiable, Codable, Hashable, Sendable {
    public enum Login: String, Codable, CaseIterable, Sendable { case password, ed25519 }
    public enum Transport: String, Codable, Sendable { case ssh, telnet }
    private var wireProtocol: Transport?
    public var transport: Transport {
        get { wireProtocol ?? .ssh }
        set { wireProtocol = newValue }
    }
    public var id = UUID()
    public var label = ""
    public var address = ""
    public var port = 22
    public var user = "root"
    public var login = Login.password
    // Optional storage keeps records from the first native build decodable.
    private var connectSeconds: Int?
    private var keepSeconds: Int?
    private var authSeconds: Int?
    public var authTimeout: Int {
        get { authSeconds ?? 30 }
        set { authSeconds = max(5, min(180, newValue)) }
    }
    private var initialCommand: String?
    public var proxy: ProxySettings?
    public var proxyProfileID: String?
    public var environment: [String: String]?
    public static func validVariable(_ name: String, _ value: String) -> Bool {
        guard let first = name.utf8.first, !(48...57).contains(first),
              name.utf8.count <= 128, value.utf8.count <= 4096,
              value.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        return name.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95 }
    }
    public var jumpID: UUID?
    private var earlierHops: [UUID]?
    public var jumpIDs: [UUID] {
        get { jumpID.map { (earlierHops ?? []) + [$0] } ?? [] }
        set {
            jumpID = newValue.last
            earlierHops = newValue.count > 1 ? Array(newValue.dropLast()) : nil
        }
    }
    public var identityID: UUID?
    public var timeout: Int {
        get { connectSeconds ?? 20 }
        set { connectSeconds = max(5, min(120, newValue)) }
    }
    public var keepAlive: Int {
        get { keepSeconds ?? 30 }
        set { keepSeconds = max(0, min(600, newValue)) }
    }
    public var startup: String {
        get { initialCommand ?? "" }
        set { initialCommand = newValue }
    }
    public var name: String { label.isEmpty ? address : label }
    public var endpoint: String { "\(address.lowercased()):\(port)" }
    public var isValid: Bool {
        (proxy == nil || (transport == .ssh && jumpID == nil && proxy?.valid == true)) &&
        (environment ?? [:]).allSatisfy { Self.validVariable($0.key, $0.value) } &&
        (1...65535).contains(port) && (transport == .telnet || !user.isEmpty) && !address.isEmpty &&
        !address.contains(where: { $0.isWhitespace || "/@".contains($0) }) &&
        !user.contains(where: \.isWhitespace) &&
        (address + user).rangeOfCharacter(from: .controlCharacters) == nil && !jumpIDs.contains(id) &&
        Set(jumpIDs).count == jumpIDs.count && (jumpIDs.isEmpty || transport == .ssh)
    }

    public init() {}
}

public struct Credential: Codable, Sendable, Equatable {
    public var secret: String
    public var passphrase: String
    public init(secret: String = "", passphrase: String = "") {
        self.secret = secret
        self.passphrase = passphrase
    }
}

public enum AlertRoute: Equatable {
    case none, activity, notification

    public static func choose(enabled: Bool, background: Bool, live: Bool) -> Self {
        guard enabled, background else { return .none }
        return live ? .activity : .notification
    }
}
