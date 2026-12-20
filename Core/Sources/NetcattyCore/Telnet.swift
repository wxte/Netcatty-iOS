import Foundation
import NIOCore
import NIOPosix

// RFC 854, 1073 and 1091. Keep parser state across TCP packet boundaries.
struct TelnetCodec {
    private enum Mode { case text, command, option(UInt8), sub, escaped }
    private var mode: Mode = .text
    private var sub: [UInt8] = []
    private var local = Set<UInt8>()
    private var remote = Set<UInt8>()
    private var pendingCR = false
    private var cols = 80, rows = 24
    private static let iac: UInt8 = 255

    static func escape(_ data: [UInt8]) -> [UInt8] {
        var result = [UInt8]()
        result.reserveCapacity(data.count)
        for b in data {
            result.append(b)
            if b == iac { result.append(iac) }
        }
        return result
    }

    func encode(_ data: [UInt8]) -> [UInt8] {
        guard !local.contains(0) else { return Self.escape(data) }
        var result = [UInt8]()
        for (i, b) in data.enumerated() {
            result.append(b)
            if b == 13 && (i + 1 == data.count || data[i + 1] != 10) { result.append(10) }
        }
        return Self.escape(result)
    }

    mutating func resize(_ width: Int, _ height: Int) -> [UInt8] {
        cols = min(65535, max(1, width))
        rows = min(65535, max(1, height))
        guard local.contains(31) else { return [] }
        let bytes = [UInt8(cols >> 8), UInt8(cols & 255), UInt8(rows >> 8), UInt8(rows & 255)]
        return [255, 250, 31] + Self.escape(bytes) + [255, 240]
    }

    mutating func feed(_ bytes: [UInt8]) -> (text: [UInt8], reply: [UInt8]) {
        var text: [UInt8] = [], reply: [UInt8] = []
        for b in bytes {
            switch mode {
            case .text:
                if b == 255 { mode = .command; continue }
                if !(pendingCR && b == 0) { text.append(b) }
                pendingCR = b == 13 && !remote.contains(0)
            case .command:
                switch b {
                case 255: text.append(255); mode = .text; pendingCR = false
                case 251...254: mode = .option(b)
                case 250: sub.removeAll(keepingCapacity: true); mode = .sub
                default: mode = .text
                }
            case .option(let op):
                switch op {
                case 251: // WILL
                    if ![0, 1, 3].contains(b) { reply += [255, 254, b] }
                    else if remote.insert(b).inserted { reply += [255, 253, b] }
                case 252:
                    if remote.remove(b) != nil { reply += [255, 254, b] }
                case 253: // DO
                    if ![0, 3, 24, 31].contains(b) { reply += [255, 252, b] }
                    else if local.insert(b).inserted {
                        reply += [255, 251, b]
                        if b == 31 { reply += resize(cols, rows) }
                    }
                default:
                    if local.remove(b) != nil { reply += [255, 252, b] }
                }
                mode = .text
            case .sub:
                if b == 255 { mode = .escaped }
                else if sub.count < 128 { sub.append(b) }
            case .escaped:
                if b == 240 {
                    if sub == [24, 1], local.contains(24) {
                        reply += [255, 250, 24, 0] + Array("xterm-256color".utf8) + [255, 240]
                    }
                    mode = .text
                } else {
                    if b == 255, sub.count < 128 { sub.append(255) }
                    mode = .sub
                }
            }
        }
        return (text, reply)
    }
}

private enum WireEvent: Sendable {
    case input(TerminalInput)
    case received([UInt8])
}

private final class Receiver: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = ByteBuffer
    let queue: AsyncThrowingStream<WireEvent, Error>.Continuation
    init(_ queue: AsyncThrowingStream<WireEvent, Error>.Continuation) { self.queue = queue }
    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let bytes = Array(unwrapInboundIn(data).readableBytesView)
        if case .dropped = queue.yield(.received(bytes)) {
            queue.finish(throwing: ChannelError.ioOnClosedChannel)
            context.close(promise: nil)
        }
    }
    func channelInactive(context: ChannelHandlerContext) {
        queue.finish()
        context.fireChannelInactive()
    }
    func errorCaught(context: ChannelHandlerContext, error: Error) {
        queue.finish(throwing: error)
        context.close(promise: nil)
    }
}

public final class TelnetConnection {
    private let channel: Channel
    private let stream: AsyncThrowingStream<WireEvent, Error>
    private let queue: AsyncThrowingStream<WireEvent, Error>.Continuation

    private init(_ channel: Channel, stream: AsyncThrowingStream<WireEvent, Error>,
                 queue: AsyncThrowingStream<WireEvent, Error>.Continuation) {
        self.channel = channel
        self.stream = stream
        self.queue = queue
    }

    public static func connect(host: Host) async throws -> TelnetConnection {
        guard host.isValid, host.transport == .telnet, host.jumpID == nil else { throw SSHFailure.invalidHost }
        try Task.checkCancellation()
        let (stream, queue) = AsyncThrowingStream.makeStream(of: WireEvent.self, bufferingPolicy: .bufferingOldest(512))
        let channel = try await ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(.seconds(Int64(host.timeout)))
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: host.keepAlive > 0 ? 1 : 0)
            .channelInitializer { $0.pipeline.addHandler(Receiver(queue)) }
            .connect(host: host.address, port: host.port).get()
        if Task.isCancelled {
            try? await channel.close()
            throw CancellationError()
        }
        return TelnetConnection(channel, stream: stream, queue: queue)
    }

    public func close() async {
        queue.finish()
        try? await channel.close()
    }

    public func shell(cols: Int, rows: Int, inputs: AsyncStream<TerminalInput>,
                      ready: @escaping @MainActor () -> Void,
                      receive: @escaping @MainActor ([UInt8]) -> Void) async throws {
        var parser = TelnetCodec()
        _ = parser.resize(cols, rows)
        let inputTask = Task { [queue] in
            for await input in inputs {
                if case .dropped = queue.yield(.input(input)) {
                    queue.finish(throwing: ChannelError.ioOnClosedChannel)
                    return
                }
            }
        }
        defer { inputTask.cancel() }
        await ready()
        for try await event in stream {
            try Task.checkCancellation()
            let bytes: [UInt8]
            switch event {
            case .input(.size(let width, let height)): bytes = parser.resize(width, height)
            case .input(.bytes(let data)): bytes = parser.encode(data)
            case .received(let data):
                let decoded = parser.feed(data)
                if !decoded.text.isEmpty { await receive(decoded.text) }
                bytes = decoded.reply
            }
            if !bytes.isEmpty { try await channel.writeAndFlush(ByteBuffer(bytes: bytes)) }
        }
    }
}
