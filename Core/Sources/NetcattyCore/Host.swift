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
    private var initialCommand: String?
    public var jumpID: UUID?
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
        (1...65535).contains(port) && (transport == .telnet || !user.isEmpty) && !address.isEmpty &&
        !address.contains(where: { $0.isWhitespace || "/@".contains($0) }) &&
        !user.contains(where: \.isWhitespace) &&
        (address + user).rangeOfCharacter(from: .controlCharacters) == nil && id != jumpID
    }

    public init() {}
}

public struct Credential: Codable, Sendable {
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
