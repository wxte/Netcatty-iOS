import Foundation
import NIOCore
import NIOPosix
import NIOSSH
@preconcurrency import Citadel

/// A single, user-started localhost service. Never accepts LAN connections.
public final class LocalForward: Identifiable, @unchecked Sendable {
    public let id = UUID()
    public let localPort: Int
    public let servicePort: Int
    private let listener: Channel
    private let clients: ForwardClients

    fileprivate init(_ channel: Channel, clients: ForwardClients, port: Int, service: Int) {
        listener = channel
        self.clients = clients
        localPort = port
        servicePort = service
    }

    public func stop() {
        listener.close(promise: nil)
        clients.closeAll()
    }
    deinit { stop() }
}

private final class ForwardClients: @unchecked Sendable {
    private let lock = NSLock()
    private var closed = false
    private var active = [ObjectIdentifier: Channel]()

    func register(_ channel: Channel) -> Bool {
        let id = ObjectIdentifier(channel)
        let accepted = lock.withLock {
            guard !closed, active.count < 32 else { return false }
            active[id] = channel
            return true
        }
        if accepted {
            channel.closeFuture.whenComplete { [weak self] _ in
                self?.lock.withLock { self?.active[id] = nil }
            }
        }
        return accepted
    }

    func closeAll() {
        let channels = lock.withLock {
            closed = true
            return Array(active.values)
        }
        for channel in channels { channel.close(promise: nil) }
    }
}

private final class LocalPipe: ChannelInboundHandler {
    typealias InboundIn = ByteBuffer
    private let peer: Channel
    init(to channel: Channel) { peer = channel }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        peer.write(unwrapInboundIn(data), promise: nil)
    }

    func channelReadComplete(context: ChannelHandlerContext) { peer.flush() }

    func channelWritabilityChanged(context: ChannelHandlerContext) {
        _ = peer.setOption(ChannelOptions.autoRead, value: context.channel.isWritable)
    }

    func channelInactive(context: ChannelHandlerContext) { peer.close(promise: nil) }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if case ChannelEvent.inputClosed = event { peer.close(mode: .output, promise: nil) }
        else { context.fireUserInboundEventTriggered(event) }
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        context.close(promise: nil)
        peer.close(promise: nil)
    }
}

extension Connection {
    public func forward(localPort: Int, servicePort: Int) async throws -> LocalForward {
        guard (localPort == 0 || (1024...65535).contains(localPort)), (1...65535).contains(servicePort) else {
            throw SSHFailure.invalidHost
        }
        try Task.checkCancellation()
        let clients = ForwardClients()
        let client = self.client
        let server = try await ServerBootstrap(group: client.eventLoop)
            .childChannelOption(ChannelOptions.allowRemoteHalfClosure, value: true)
            .childChannelInitializer { channel in
                guard let source = channel.remoteAddress, clients.register(channel) else {
                    return channel.eventLoop.makeFailedFuture(ChannelError.ioOnClosedChannel)
                }
                let ready = channel.eventLoop.makePromise(of: Void.self)
                let destination = SSHChannelType.DirectTCPIP(targetHost: "127.0.0.1", targetPort: servicePort,
                                                               originatorAddress: source)
                Task {
                    do {
                        let remote = try await client.createDirectTCPIPChannel(using: destination) { remote in
                            do {
                                try remote.pipeline.syncOperations.addHandler(LocalPipe(to: channel))
                                try channel.pipeline.syncOperations.addHandler(LocalPipe(to: remote))
                                return remote.eventLoop.makeSucceededVoidFuture()
                            } catch { return remote.eventLoop.makeFailedFuture(error) }
                        }
                        channel.closeFuture.whenComplete { _ in remote.close(promise: nil) }
                        ready.succeed(())
                    } catch {
                        ready.fail(error)
                        channel.close(promise: nil)
                    }
                }
                return ready.futureResult
            }
            .bind(host: "127.0.0.1", port: localPort).get()
        guard let port = server.localAddress?.port, !Task.isCancelled else {
            server.close(promise: nil)
            clients.closeAll()
            throw CancellationError()
        }
        return LocalForward(server, clients: clients, port: port, service: servicePort)
    }
}
