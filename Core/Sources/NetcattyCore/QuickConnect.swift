import Darwin
import Foundation

/// A destination to review in the connection form. Omitted fields retain their defaults.
public struct QuickConnect: Equatable, Sendable {
    public let hostname: String
    public let username: String?
    public let port: Int?
    public let transport: Host.Transport

    /// Accept only connection parameters. Never interpret shell syntax, credentials or remote commands.
    public static func parse(_ input: String) -> QuickConnect? {
        guard input.utf8.count <= 2048,
              input.rangeOfCharacter(from: .newlines) == nil,
              !input.unicodeScalars.contains(where: { $0 != "\t" && CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        let words = input.split(whereSeparator: \.isWhitespace)
        guard let first = words.first else { return nil }
        var target = first
        var transport = Host.Transport.ssh
        var username: String?
        var port: Int?
        let prefix = first.lowercased()
        switch prefix {
        case "ssh":
            var arguments = words.dropFirst()
            var destination: Substring?
            while let argument = arguments.popFirst() {
                if !argument.hasPrefix("-") {
                    guard destination == nil else { return nil }
                    destination = argument
                    continue
                }
                let option = argument.prefix(2)
                guard option == "-p" || option == "-l" else { return nil }
                var value = argument.dropFirst(2)
                if value.isEmpty {
                    guard let next = arguments.popFirst() else { return nil }
                    value = next
                } else if value.first == "=" {
                    value = value.dropFirst()
                }
                if option == "-p" {
                    guard port == nil, let number = parsePort(value) else { return nil }
                    port = number
                } else {
                    guard username == nil else { return nil }
                    username = String(value)
                }
            }
            guard let destination else { return nil }
            target = destination
        case "telnet":
            guard (2...3).contains(words.count) else { return nil }
            transport = .telnet
            target = words[1]
            if words.count == 3 {
                guard let number = parsePort(words[2]) else { return nil }
                port = number
            }
        default:
            guard words.count == 1 else { return nil }
            if prefix.hasPrefix("ssh://") {
                target = first.dropFirst("ssh://".count)
            } else if prefix.hasPrefix("telnet://") {
                transport = .telnet
                target = first.dropFirst("telnet://".count)
            }
        }

        // JumpServer uses the preceding @ segments as one login name.
        if let separator = target.lastIndex(of: "@") {
            guard username == nil else { return nil }
            username = String(target[..<separator])
            target = target[target.index(after: separator)...]
        }
        if let username {
            let segments = username.split(separator: "@", omittingEmptySubsequences: false)
            guard transport == .ssh, segments.count <= 3, segments.allSatisfy({ segment in
                !segment.isEmpty && segment.first != "-" &&
                    segment.allSatisfy { $0.isLetter || $0.isNumber || "._+-".contains($0) }
            }) else { return nil }
        }

        let host: Substring
        let suffix: Substring
        if target.first == "[" {
            guard let end = target.firstIndex(of: "]") else { return nil }
            host = target[target.index(after: target.startIndex)..<end]
            guard isIPv6(host) else { return nil }
            suffix = target[target.index(after: end)...]
        } else if target.contains(":"), isIPv6(target) {
            // An unbracketed IPv6 address never carries a port.
            host = target
            suffix = ""
        } else {
            host = target.prefix { $0 != ":" }
            guard isHostname(host) else { return nil }
            suffix = target.dropFirst(host.count)
        }
        if !suffix.isEmpty {
            guard port == nil, suffix.first == ":", let number = parsePort(suffix.dropFirst()) else { return nil }
            port = number
        }
        return QuickConnect(hostname: String(host), username: username, port: port, transport: transport)
    }

    private static func parsePort(_ value: Substring) -> Int? {
        guard value.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = Int(value), (1...65535).contains(port) else { return nil }
        return port
    }

    private static func isIPv6(_ value: Substring) -> Bool {
        var address = in6_addr()
        return inet_pton(AF_INET6, String(value), &address) == 1
    }

    private static func isHostname(_ value: Substring) -> Bool {
        guard (1...253).contains(value.utf8.count) else { return false }
        if value.allSatisfy({ $0.isNumber || $0 == "." }) {
            var address = in_addr()
            return inet_pton(AF_INET, String(value), &address) == 1
        }
        return value.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
        }
    }
}
