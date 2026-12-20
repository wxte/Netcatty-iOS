import Foundation
import CryptoKit
import NIOCore
import NIOSSH
@preconcurrency import Citadel

public enum SSHFailure: Error {
    case unknownHost(String), changedHost, invalidHost, invalidKey, untrustedJump

    public static func fingerprint(_ key: String) -> String {
        let parts = key.split(separator: " ")
        guard parts.count > 1, let bytes = Data(base64Encoded: String(parts[1])) else { return "" }
        let hash = Data(SHA256.hash(data: bytes)).base64EncodedString()
        return "SHA256:" + hash.replacingOccurrences(of: "=", with: "")
    }

    static func check(_ key: String, pinned: String?) throws {
        guard !fingerprint(key).isEmpty else { throw SSHFailure.changedHost }
        guard let pinned else { throw SSHFailure.unknownHost(key) }
        guard key == pinned else { throw SSHFailure.changedHost }
    }
}

// NIO may wrap authentication errors. Retain only the public-key decision for the UI.
private final class HostValidator: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    let pinned: String?
    private let lock = NSLock()
    private var failure: Error?
    init(_ pinned: String?) { self.pinned = pinned }
    var error: Error? { lock.withLock { failure } }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise promise: EventLoopPromise<Void>) {
        do {
            try SSHFailure.check(String(openSSHPublicKey: hostKey), pinned: pinned)
            promise.succeed(())
        } catch {
            lock.withLock { self.failure = error }
            promise.fail(error)
        }
    }
}

public enum TerminalInput: Sendable {
    case bytes([UInt8])
    case size(Int, Int)
}

public final class JumpRoute: Sendable {
    let host: Host
    let credential: Credential
    let pinned: String?
    let previous: JumpRoute?
    public init(host: Host, credential: Credential, pinned: String?, previous: JumpRoute? = nil) {
        self.previous = previous
        self.host = host
        self.credential = credential
        self.pinned = pinned
    }
}

public final class Connection {
    let client: SSHClient
    private let environment: [String: String]
    private let gateway: Connection?
    private init(_ client: SSHClient, gateway: Connection?, environment: [String: String]) {
        self.environment = environment
        self.client = client
        self.gateway = gateway
    }

    public static func connect(host: Host, credential: Credential, pinned: String?,
                               jump: JumpRoute? = nil) async throws -> Connection {
        guard host.isValid, host.transport == .ssh else { throw SSHFailure.invalidHost }
        guard host.jumpID == jump?.host.id, Array(host.jumpIDs.dropLast()) == (jump?.host.jumpIDs ?? []) else { throw SSHFailure.untrustedJump }
        let validator = HostValidator(pinned)
        let auth: @Sendable () -> SSHAuthenticationMethod
        switch host.login {
        case .password:
            auth = { .passwordBased(username: host.user, password: credential.secret) }
        case .ed25519:
            let pass = credential.passphrase
            let text = credential.secret.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            if text.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") {
                do {
                    let key = try Curve25519.Signing.PrivateKey(sshEd25519: text, decryptionKey: pass.isEmpty ? nil : Data(pass.utf8))
                    auth = { .ed25519(username: host.user, privateKey: key) }
                } catch { throw SSHFailure.invalidKey }
            } else if let key = try? P256.Signing.PrivateKey(pemRepresentation: text) {
                auth = { .p256(username: host.user, privateKey: key) }
            } else if let key = try? P384.Signing.PrivateKey(pemRepresentation: text) {
                auth = { .p384(username: host.user, privateKey: key) }
            } else if let key = try? P521.Signing.PrivateKey(pemRepresentation: text) {
                auth = { .p521(username: host.user, privateKey: key) }
            } else { throw SSHFailure.invalidKey }
        }
        try Task.checkCancellation()
        var settings = SSHClientSettings(host: host.proxy?.host ?? host.address, port: host.proxy?.port ?? host.port,
                                         authenticationMethod: auth, hostKeyValidator: .custom(validator))
        if let proxy = host.proxy {
            settings.prepareTransport = { channel in
                try channel.pipeline.syncOperations.addHandler(
                    ProxyNegotiator(proxy: proxy, destination: host.address, port: host.port))
            }
        }
        settings.connectTimeout = .seconds(Int64(host.timeout))
        settings.authenticationTimeout = .seconds(Int64(host.authTimeout))
        settings.tcpKeepAliveSeconds = host.keepAlive
        var gateway: Connection?
        if let jump {
            guard let trusted = jump.pinned else { throw SSHFailure.untrustedJump }
            do {
                gateway = try await connect(host: jump.host, credential: jump.credential, pinned: trusted, jump: jump.previous)
            } catch SSHFailure.changedHost { throw SSHFailure.untrustedJump }
            catch SSHFailure.unknownHost { throw SSHFailure.untrustedJump }
        }
        do {
            try Task.checkCancellation()
            let client: SSHClient
            if let gateway { client = try await gateway.client.jump(to: settings) }
            else { client = try await SSHClient.connect(to: settings) }
            if Task.isCancelled {
                try? await client.close()
                throw CancellationError()
            }
            return Connection(client, gateway: gateway, environment: host.environment ?? [:])
        } catch {
            await gateway?.close()
            throw validator.error ?? error
        }
    }

    public func close() async {
        try? await client.close()
        await gateway?.close()
    }

    @available(macOS 15, *)
    public func shell(cols: Int, rows: Int, inputs: AsyncStream<TerminalInput>,
                      ready: @escaping @MainActor () -> Void,
                      receive: @escaping @MainActor ([UInt8]) -> Void) async throws {
        let request = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true, term: "xterm-256color", terminalCharacterWidth: max(1, cols),
            terminalRowHeight: max(1, rows), terminalPixelWidth: 0, terminalPixelHeight: 0,
            terminalModes: .init([.ECHO: 1]))
        let variables = environment.sorted { $0.key < $1.key }.map {
            SSHChannelRequestEvent.EnvironmentRequest(wantReply: false, name: $0.key, value: $0.value)
        }
        try await client.withPTY(request, environment: variables) { inbound, writer in
            let send = Task {
                do {
                    // One writer keeps keystrokes, pastes and window changes in order.
                    for await input in inputs {
                        try Task.checkCancellation()
                        switch input {
                        case .bytes(let data):
                            for start in stride(from: 0, to: data.count, by: 16_384) {
                                try Task.checkCancellation()
                                try await writer.write(ByteBuffer(bytes: data[start..<min(start+16_384, data.count)]))
                            }
                        case .size(let width, let height):
                            try await writer.changeSize(cols: max(1, width), rows: max(1, height),
                                                        pixelWidth: 0, pixelHeight: 0)
                        }
                    }
                } catch {
                    if !Task.isCancelled { await self.close() }
                }
            }
            defer { send.cancel() }
            await ready()
            for try await block in inbound {
                try Task.checkCancellation()
                switch block {
                case .stdout(let buffer), .stderr(let buffer):
                    await receive(Array(buffer.readableBytesView))
                }
            }
        }
    }
}
