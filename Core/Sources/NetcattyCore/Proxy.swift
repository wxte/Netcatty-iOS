import Foundation
import NIOCore
import Darwin

public struct ProxySettings: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Sendable { case http, socks5 }
    public var type = Kind.http
    public var host = ""
    public var port = 8080
    public var username = ""
    public var password = ""
    public init() {}
    public var valid: Bool {
        !host.isEmpty && (1...65535).contains(port) && !host.contains(where: { "/@[]".contains($0) || $0.isWhitespace }) &&
            (host + username + password).rangeOfCharacter(from: .controlCharacters) == nil &&
            (type != .http || !username.contains(":")) && (username.isEmpty ? password.isEmpty :
                (username.utf8.count <= 255 && password.utf8.count <= 255 && (type == .http || !password.isEmpty)))
    }
}

public enum ProxyFailure: LocalizedError {
    case invalid, rejected, protocolError
    public var errorDescription: String? {
        switch self {
        case .invalid: return "请检查代理地址、端口、认证和目标地址。"
        case .rejected: return "代理拒绝了连接，请检查代理账户和目标主机。"
        case .protocolError: return "未收到有效的代理响应，请检查代理类型。"
        }
    }
}

// Installed before NIOSSH. Only signal channelActive after the configured relay
// has accepted the destination. Preserve any SSH banner coalesced with its reply.
final class ProxyNegotiator: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    typealias InboundOut = ByteBuffer
    typealias OutboundOut = ByteBuffer
    private enum State { case http, method, login, address, open }
    private var state: State
    private var input = [UInt8]()
    private let start: [UInt8]
    private let request: [UInt8]
    private let auth: [UInt8]

    init(proxy: ProxySettings, destination: String, port: Int) throws {
        guard proxy.valid, (1...65535).contains(port), !destination.isEmpty,
              destination.utf8.count <= 255,
              destination.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) ||
                (97...122).contains($0) || [45,46,58,95].contains($0) }) else { throw ProxyFailure.invalid }
        var v4 = in_addr(), v6 = in6_addr()
        let isV6 = inet_pton(AF_INET6, destination, &v6) == 1
        guard isV6 || !destination.contains(":") else { throw ProxyFailure.invalid }
        if proxy.type == .http {
            state = .http
            let endpoint = (isV6 ? "[" + destination + "]" : destination) + ":" + String(port)
            var header = "CONNECT \(endpoint) HTTP/1.1\r\nHost: \(endpoint)\r\n"
            if !proxy.username.isEmpty {
                let creds = Data((proxy.username + ":" + proxy.password).utf8).base64EncodedString()
                header += "Proxy-Authorization: Basic \(creds)\r\n"
            }
            start = Array((header + "\r\n").utf8)
            auth = []
            request = []
        } else {
            state = .method
            if proxy.username.isEmpty { auth = []; start = [5, 1, 0] }
            else {
                var credentials: [UInt8] = [1, UInt8(proxy.username.utf8.count)]
                credentials += proxy.username.utf8
                credentials.append(UInt8(proxy.password.utf8.count))
                credentials += proxy.password.utf8
                auth = credentials
                start = [5, 1, 2]
            }
            var address: [UInt8] = [5, 1, 0]
            if isV6 { address += [4] + withUnsafeBytes(of: &v6) { Array($0) } }
            else if inet_pton(AF_INET, destination, &v4) == 1 {
                address += [1] + withUnsafeBytes(of: &v4) { Array($0) }
            } else { address += [3, UInt8(destination.utf8.count)] + Array(destination.utf8) }
            request = address + [UInt8(port >> 8), UInt8(port & 255)]
        }
    }

    func channelActive(context: ChannelHandlerContext) {
        context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: start)), promise: nil)
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        if state == .open { context.fireChannelRead(data); return }
        let incoming = unwrapInboundIn(data)
        input += incoming.readableBytesView
        do {
            while state != .open {
                switch state {
                case .http:
                    guard let end = Data(input.prefix(16384)).range(of: Data([13, 10, 13, 10]))?.upperBound else {
                        if input.count >= 16384 { throw ProxyFailure.protocolError }
                        return
                    }
                    let line = String(decoding: input.prefix(end).prefix(while: { $0 != 13 }), as: UTF8.self).split(separator: " ")
                    guard line.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(String(line[0])),
                          let code = Int(line[1]), (200...299).contains(code) else { throw ProxyFailure.rejected }
                    input.removeFirst(end)
                    state = .open
                case .method, .login:
                    guard input.count >= 2 else { return }
                    let greeting = state == .method
                    guard input[0] == (greeting ? 5 : 1), input[1] == (greeting && !auth.isEmpty ? 2 : 0) else {
                        throw ProxyFailure.rejected
                    }
                    input.removeFirst(2)
                    state = greeting && !auth.isEmpty ? .login : .address
                    context.writeAndFlush(wrapOutboundOut(ByteBuffer(bytes: state == .login ? auth : request)), promise: nil)
                case .address:
                    guard input.count >= 5 else { return }
                    guard input[0] == 5, input[1] == 0, input[2] == 0 else { throw ProxyFailure.rejected }
                    let count: Int
                    switch input[3] {
                    case 1: count = 10
                    case 3: count = 7 + Int(input[4])
                    case 4: count = 22
                    default: throw ProxyFailure.protocolError
                    }
                    guard input.count >= count else { return }
                    input.removeFirst(count)
                    state = .open
                case .open: break
                }
            }
            context.fireChannelActive()
            if !input.isEmpty {
                context.fireChannelRead(wrapInboundOut(ByteBuffer(bytes: input)))
                input = []
            }
        } catch {
            context.fireErrorCaught(error)
            context.close(promise: nil)
        }
    }
}
