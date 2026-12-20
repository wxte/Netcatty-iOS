import Foundation
@testable import NetcattyCore
import NIOCore
@testable import Citadel
if CommandLine.arguments.dropFirst().first == "interop" {
    let data = try Data(contentsOf:URL(fileURLWithPath:"build/fromMobile.json"))
    let shelf = try Shelf().importing(data, password:"netcatty 本地测试用例").shelf
    precondition(shelf.total == 5 && shelf.profiles[0].host.environment?["LANG"] == "zh_CN.UTF-8")
    let output = try shelf.archive(password:"netcatty 本地测试用例")
    try output.write(to: URL(fileURLWithPath:"build/fromNative.json"))
    let v2 = try Data(contentsOf: URL(fileURLWithPath:"build/mobileV2.json"))
    let password = "netcatty 本地测试用例"
    let first = try SyncPlan.prepare(local: Shelf(), baseline: nil, remote: v2, password: password, device: "ios")
    precondition(first.upload == nil)
    var edited = first.shelf
    edited.profiles[0].host.label = "Swift"
    var replacement = Snippet()
    replacement.name = "Date"
    replacement.command = "date"
    edited.snippets = [replacement]
    edited.groups = ["测试组"]
    let next = try SyncPlan.prepare(local: edited, baseline: first.checkpoint, remote: v2, password: password, device: "ios")
    precondition(next.upload != nil)
    let again = try SyncPlan.prepare(local: next.shelf, baseline: next.checkpoint, remote: next.checkpoint,
                                     password: password, device: "ios")
    precondition(!again.changed && again.upload == nil)
    try next.checkpoint.write(to: URL(fileURLWithPath:"build/nativeV2.json"))
    try checkConcurrentEdits()
    print("Imported encrypted Flutter archive, native backup passed")
    exit(0)
}
var buf = ByteBuffer()
for count in 0...64 {
    var packet = ByteBuffer(bytes: Array(repeating: UInt8(0), count: count))
    packet.moveReaderIndex(forwardBy: count)
    packet.writeSSHString("终端")
    precondition(packet.readInteger(as: UInt32.self) == 6)
    precondition(packet.readString(length: 6) == "终端")
}
print("65 UTF-8 buffer boundary cases passed")
try SFTPMessageSerializer().encode(data: .rename(.init(requestId:2,oldPath:"/a", newPath:"/文件.dat",flags:0)),out:&buf)
let expectedSize = 1 + 4 + 4 + 2 + 4 + "/文件.dat".utf8.count
precondition(buf.readInteger(as:UInt32.self) == UInt32(expectedSize))
precondition(buf.readableBytes == expectedSize)
print("Zero-capacity SFTP v3 rename buffer passed")
let legacy = Data(#"{"hosts":[{"id":"a","protocol":"ssh","label":"ssh","hostname":"local.invalid","username":"a","password":"x"},{"id":"t","protocol":"telnet","hostname":"test.invalid","port":23}],"snippets":[{"id":"b","label":"ping","command":"echo ok"}],"keys":[]}"#.utf8)
let shelf = try Shelf().importing(legacy).shelf
let encrypted = try shelf.archive(password:"abc测试123")
let decoded = try Shelf().importing(encrypted, password:"abc测试123")
precondition(decoded.added == 3 && decoded.shelf.profiles[1].host.transport == .telnet)
print("Legacy vault -> encrypted backup -> restore passed")
var tel = NetcattyCore.Host()
tel.address = "127.0.0.1"
tel.port = Int(CommandLine.arguments[3])!
tel.transport = .telnet
let link = try await TelnetConnection.connect(host: tel)
let (tin, tsend) = AsyncStream<TerminalInput>.makeStream()
var tresult = [UInt8]()
try await link.shell(cols:80,rows:24,inputs:tin) { } receive: { bytes in
    tresult += bytes
    if String(decoding: tresult,as:UTF8.self) == "hello\r\n" {
        tsend.yield(.size(90,32))
        tsend.yield(.bytes(Array("Hi-Netcatty\r".utf8)))
    }
}
precondition(String(decoding:tresult,as:UTF8.self) == "hello\r\npassed-telnet\r\n")
await link.close()
print("Telnet fragmentation, NAWS resize, TTYPE and echo passed")
var host = NetcattyCore.Host()
host.address = "127.0.0.1"
host.port = Int(CommandLine.arguments[1])!
host.user = "tester"
host.environment = ["LANG": "en_US.UTF-8"]
let login = Credential(secret: ProcessInfo.processInfo.environment["TEST_LOGIN"]!)
var pin: String?
do {
    let c = try await Connection.connect(host: host, credential: login, pinned: nil)
    await c.close()
    fatalError("untrusted key accepted")
} catch SSHFailure.unknownHost(let key) {
    pin = key
    print("First-use key captured")
}
do {
    let c = try await Connection.connect(host: host, credential: login, pinned: "changed")
    await c.close()
    fatalError("wrong key accepted")
} catch SSHFailure.changedHost { print("Changed key rejected") }
let c = try await Connection.connect(host: host, credential: login, pinned: pin)
print("Pinned server authenticated")
try await checkCatty(c)
let tunnel = try await c.forward(localPort: 0, servicePort: host.port)
var forwarded = host
forwarded.port = tunnel.localPort
let localService = try await Connection.connect(host: forwarded, credential: login, pinned: pin)
_ = try await localService.list(".")
await localService.close()
tunnel.stop()
print("Loopback-only SSH port forwarding with pinned service passed")
var edHost = host
edHost.login = .ed25519
let text = ProcessInfo.processInfo.environment["TEST_EPHEMERAL"]!.replacingOccurrences(of: "\n", with: "\r\n")
let ed = try await Connection.connect(host: edHost, credential: Credential(secret: text, passphrase: login.secret), pinned: pin)
await ed.close()
print("Encrypted Ed25519 with CRLF passed")
for key in ProcessInfo.processInfo.environment["TEST_CURVES"]!.split(separator: "|") {
    let test = try await Connection.connect(host: edHost, credential: Credential(secret: String(key)), pinned: pin)
    await test.close()
}
print("ECDSA P256/P384/P521 PEM passed")
let local = URL(fileURLWithPath:CommandLine.arguments[2])
let zipFolder = local.appendingPathComponent("目录")
try FileManager.default.createDirectory(at: zipFolder, withIntermediateDirectories: true)
try Data("测试".utf8).write(to: zipFolder.appendingPathComponent("文本.txt"))
try Data().write(to: zipFolder.appendingPathComponent("empty"))
let block = local.appendingPathComponent("block.bin")
try Data((0..<230000).map { UInt8($0 % 251) }).write(to: block)
let archive = local.appendingPathComponent("fixture.zip")
try await ZipWriter.create([zipFolder, block], at: archive, progress: nil)
do {
    try await ZipWriter.create([block], at: archive, progress: nil)
    fatalError("duplicate zip")
} catch FileFailure.duplicate {}
print("Streamed ZIP with Unicode folder and empty file passed")
let (home, _) = try await c.list(".")
try await c.makeDirectory("示例", at:home)
let path = try RemotePath.child("示例", of: home)
let data = Data((0..<99001).map { UInt8(truncatingIfNeeded: $0) })
let source = local.appendingPathComponent("upload.dat")
try data.write(to: source)
let cancelAfterFirstBlock: FileProgress = { completed, total in
    if completed > 0 {
        precondition(total == 99001)
        withUnsafeCurrentTask { task in task?.cancel() }
    }
}
let canceledUpload = Task { try await c.upload(source, to:path, progress:cancelAfterFirstBlock) }
do { try await canceledUpload.value; fatalError("Canceled upload finished") }
catch is CancellationError {}
let (_, partials) = try await c.list(path)
precondition(partials.isEmpty)
print("Canceled upload leaves no partial file, shell connection usable passed")
try await c.upload(source, to:path)
let (_, uploaded) = try await c.list(path)
precondition(uploaded.count == 1)
try Data("this must not overwrite".utf8).write(to: source)
var duplicateBlocked = false
do { try await c.upload(source, to: path) }
catch { duplicateBlocked = true }
precondition(duplicateBlocked)
let (_, afterDuplicate) = try await c.list(path)
precondition(afterDuplicate.count == 1 && afterDuplicate[0].name == "upload.dat")
print("Existing target protected and temporary file cleanup passed")
try await c.rename(uploaded[0], to:"文件.dat", at:path)
let (_, renamed) = try await c.list(path)
let output = local.appendingPathComponent("download.dat")
try await c.download(renamed[0], at:path, to:output)
let cancelRoot = local.appendingPathComponent("Cancel")
try FileManager.default.createDirectory(at:cancelRoot,withIntermediateDirectories:false)
let cancelOutput = cancelRoot.appendingPathComponent("cancel.dat")
let canceledDownload = Task {
    try await c.download(renamed[0], at:path, to:cancelOutput,progress:cancelAfterFirstBlock)
}
do { try await canceledDownload.value; fatalError("Canceled download finished") }
catch is CancellationError {}
let leftovers = try FileManager.default.contentsOfDirectory(atPath:cancelRoot.path)
precondition(leftovers.isEmpty)
print("Canceled download cleanup and progress passed")
do {
    try await c.download(renamed[0], at:path, to:cancelOutput, maxBytes:100)
    fatalError("Oversized text should not be editable")
} catch FileFailure.notText {}
print("Text size limit passed")
let copy = try Data(contentsOf:output)
precondition(data == copy)
let emptyURL = local.appendingPathComponent("empty.txt")
try Data().write(to: emptyURL)
try await c.upload(emptyURL, to: path)
let (_, containingEmpty) = try await c.list(path)
let emptyItem = containingEmpty.first(where: { $0.name == "empty.txt" })!
let emptyOut = local.appendingPathComponent("empty-out")
try await c.download(emptyItem, at: path, to: emptyOut)
let emptyResult = try Data(contentsOf: emptyOut)
precondition(emptyResult.isEmpty)
try await c.remove(emptyItem, at:path)
print("Zero-length file passed")
try await c.remove(renamed[0], at:path)
let (_, dirs) = try await c.list(home)
try await c.remove(dirs.first(where: { $0.name == "示例" })!, at:home)
print("SFTP 99,001-byte round trip, Unicode rename, mkdir, delete passed")
let concurrent = try await Connection.connect(host: host, credential: login, pinned: pin)
async let first = c.list(home)
async let second = concurrent.list(home)
let firstResult = try await first, secondResult = try await second
precondition(firstResult.0 == secondResult.0)
let panelA = FileDirectory(link:c, title:"A", path:home)
let panelB = FileDirectory(link:concurrent, title:"B", path:home)
try await panelA.rename(nil,to:"second")
try await panelA.save("你好-world", as:"edit.txt")
let (srcLocation, srcRows) = try await panelA.listing()
let destLocation = panelB.moving(to:try RemotePath.child("second",of:home))
let item = srcRows.first { $0.name == "edit.txt" }!
try await srcLocation.copy(item, to:destLocation, progress:nil)
let (_, destRows) = try await destLocation.listing()
let folder = try FileDirectory.temporary()
let file = try await destLocation.stage(destRows[0],in:folder,text:true,progress:nil)
let valueRead = try String(contentsOf:file,encoding:.utf8)
precondition(valueRead == "你好-world")
try await concurrent.setMode(0o640, item:destRows[0], at:destLocation.path)
let (_, perms) = try await destLocation.listing()
precondition(perms.first?.mode == 0o640)
try await panelA.rename(nil, to: "third")
let (_, entries) = try await panelA.listing()
let newParent = panelB.moving(to:try RemotePath.child("third",of:home))
let secondFolder = entries.first { $0.name == "second" }!
try await panelA.copy(secondFolder, to:newParent, progress:nil)
let (_, nested) = try await newParent.moving(to: try RemotePath.child("second", of:newParent.path)).listing()
precondition(nested.count == 1 && nested[0].name == "edit.txt")
print("Permissions and recursive SFTP copy across sessions passed")
let replacement = try await concurrent.replaceText("edit.txt", at: destLocation.path, mode: 0o640,
    expected: Data(valueRead.utf8), with: "modified")
do {
    _ = try await concurrent.replaceText("edit.txt", at: destLocation.path, mode: 0o640,
        expected: Data("replaced".utf8), with: "must not be written")
    fatalError("stale original accepted")
} catch FileFailure.conflict {}
let (_, afterSaving) = try await destLocation.listing()
let savedText = afterSaving.first { $0.name == "edit.txt" }!
precondition(savedText.mode == 0o640 && replacement.hasSuffix(".bak"))
let verification = try FileDirectory.temporary()
let savedFile = try await destLocation.stage(savedText, in: verification, text: true, progress: nil)
let savedContents = try String(contentsOf:savedFile, encoding:.utf8)
precondition(savedContents == "modified")
try FileManager.default.removeItem(at: verification)
print("Remote replacement with backup, permissions and concurrent edit protection passed")
try await destLocation.remove(destRows[0])
try FileManager.default.removeItem(at:folder)
print("Dual-panel transfer, UTF-8 editing and readback passed")
await concurrent.close()
print("Concurrent SFTP sessions passed")
let (stream, stdin) = AsyncStream.makeStream(of:TerminalInput.self)
let (ready, shellStarted) = AsyncStream.makeStream(of: Void.self)
var outputBytes = [UInt8]()
let interactive = Task {
    defer { shellStarted.finish() }
    try await c.shell(cols: 80, rows: 24, inputs:stream) {
        stdin.yield(.size(91, 37))
        shellStarted.yield(())
    } receive: { bytes in outputBytes.append(contentsOf:bytes) }
}
var started = ready.makeAsyncIterator()
guard await started.next() != nil else { fatalError("PTY did not start") }

// Keep the interactive channel open on the same connection throughout these checks.
func expectExecChannels(_ connection: Connection, opened: Int, closed: Int) async throws {
    for _ in 0..<40 {
        let status = try await connection.performCatty(.inspect(.compose), timeout: 3)
        if status == "退出码：0\nopened=\(opened) closed=\(closed)\n" { return }
        try await Task.sleep(for: .milliseconds(25))
    }
    fatalError("Unexpected exec channel lifecycle")
}
let diagnostic = CattyDiagnostic("uptime", observed: [])!
let failed = try await c.performCatty(.diagnostic(diagnostic), timeout: 4)
precondition(failed.hasPrefix("退出码：7\n") && failed.contains("fixture-output") && failed.contains("fixture-error"))
print("Catty nonzero exit status and merged output passed")
do {
    _ = try await c.performCatty(.diagnostic(CattyDiagnostic("date -u", observed: [])!), timeout: 4)
    fatalError("Missing exit status was interpreted as success")
} catch SSHExecError.commandExecFailed {}
print("Catty missing exit status rejected")
do {
    _ = try await c.performCatty(.diagnostic(CattyDiagnostic("nproc", observed: [])!), timeout: 4)
    fatalError("Combined stdout/stderr limit was ignored")
} catch CitadelError.commandOutputTooLarge {}
print("Catty combined stdout/stderr limit passed")
do {
    _ = try await c.performCatty(.inspect(.images), timeout: 0)
    fatalError("An expired command was accepted")
} catch CattyError.timeout {}
let cancelledBeforeStart = Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return try await c.performCatty(.inspect(.images), timeout: 3)
}
do {
    _ = try await cancelledBeforeStart.value
    fatalError("An already cancelled command was accepted")
} catch is CancellationError {}
try await expectExecChannels(c, opened: 0, closed: 0)
let began = ContinuousClock.now
do {
    _ = try await c.performCatty(.inspect(.images), timeout: 1)
    fatalError("A blocked command did not time out")
} catch CattyError.timeout {}
precondition(began.duration(to: .now) < .seconds(5))
try await expectExecChannels(c, opened: 1, closed: 1)
let blocked = Task { try await c.performCatty(.inspect(.images), timeout: 10) }
try await expectExecChannels(c, opened: 2, closed: 1)
blocked.cancel()
do {
    _ = try await blocked.value
    fatalError("A cancelled command completed")
} catch is CancellationError {}
try await expectExecChannels(c, opened: 2, closed: 2)
print("Catty timeout and cancellation before execution and with peer-observed close passed")
stdin.yield(.bytes(Array("Hello-Netcatty\n".utf8)))
try await interactive.value
let value = String(decoding:outputBytes,as:UTF8.self)
precondition(value.contains("RECEIVED-Hello-Netcatty"))
print("PTY resize, input and echo after cancelled exec channels passed")
await c.close()
var target = host
target.id = UUID()
target.jumpID = host.id
let hop = JumpRoute(host:host,credential:login,pinned:pin)
let jumped = try await Connection.connect(host:target, credential:login, pinned:pin, jump:hop)
_ = try await jumped.list(".")
await jumped.close()
print("Jump host with pinned target and SFTP passed")
var last = host
last.id = UUID()
last.jumpIDs = [host.id, target.id]
let secondRelay = JumpRoute(host: target, credential: login, pinned: pin, previous: hop)
let chain = try await Connection.connect(host: last, credential: login, pinned: pin, jump: secondRelay)
_ = try await chain.list(".")
await chain.close()
print("Two pinned SSH jumps and SFTP passed")
for kind in [ProxySettings.Kind.http, .socks5] {
    var relay = ProxySettings()
    relay.type = kind
    relay.host = "127.0.0.1"
    relay.port = Int(ProcessInfo.processInfo.environment["TEST_FIXTURE"]!)!
    if kind == .socks5 { relay.username = "ab"; relay.password = "cd" }
    var destination = host
    destination.proxy = relay
    let connection = try await Connection.connect(host: destination, credential: login, pinned: pin)
    _ = try await connection.list(".")
    await connection.close()
    print("SSH via \(kind.rawValue) and SFTP with shared first packet passed")
}
