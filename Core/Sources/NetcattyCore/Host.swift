import Foundation

public struct Host: Identifiable, Codable, Hashable, Sendable {
    public enum Login: String, Codable, CaseIterable, Sendable { case password, ed25519 }
    public var id = UUID()
    public var label = ""
    public var address = ""
    public var port = 22
    public var user = "root"
    public var login = Login.password
    public var name: String { label.isEmpty ? address : label }
    public var endpoint: String { "\(address.lowercased()):\(port)" }
    public var isValid: Bool {
        (1...65535).contains(port) && !user.isEmpty && !address.isEmpty &&
        !address.contains(where: { $0.isWhitespace || "/@".contains($0) }) &&
        !user.contains(where: \.isWhitespace)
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
