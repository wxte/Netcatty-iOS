import XCTest
import NIOCore
@testable import Citadel

final class SFTPTests: XCTestCase {
    func testV3RenameHasNoTrailingFlags() throws {
        let old = "/a", new = "/文件.dat"
        var packet = ByteBuffer()
        try SFTPMessageSerializer().encode(
            data: .rename(.init(requestId: 2, oldPath: old, newPath: new, flags: 0)), out: &packet)
        let length = try XCTUnwrap(packet.readInteger(as: UInt32.self))
        XCTAssertEqual(Int(length), packet.readableBytes)
        XCTAssertEqual(packet.readInteger(as: UInt8.self), 18)
        XCTAssertEqual(packet.readInteger(as: UInt32.self), 2)
        for path in [old, new] {
            let size = try XCTUnwrap(packet.readInteger(as: UInt32.self))
            XCTAssertEqual(packet.readString(length: Int(size)), path)
        }
        XCTAssertEqual(packet.readableBytes, 0)
    }
}
