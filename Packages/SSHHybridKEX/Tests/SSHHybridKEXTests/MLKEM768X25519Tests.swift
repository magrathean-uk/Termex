import XCTest
@testable import SSHHybridKEX

#if canImport(CryptoKit) && compiler(>=6.2)
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
final class MLKEM768X25519Tests: XCTestCase {
    func testPeersAndSingleUse() throws {
        let client = try MLKEM768X25519.Client()
        XCTAssertEqual(client.publicField.count, 1216)
        let server = try MLKEM768X25519.respond(to: client.publicField)
        XCTAssertEqual(server.publicField.count, 1120)
        XCTAssertEqual(try client.finish(serverField: server.publicField), server.sharedSecret)
        XCTAssertThrowsError(try client.finish(serverField: server.publicField))
    }

    func testInvalidPeerInputs() throws {
        let client = try MLKEM768X25519.Client()
        for length in [0, 1215, 1217] {
            XCTAssertThrowsError(try MLKEM768X25519.respond(to: Data(repeating: 0, count: length)))
        }
        var noncanonical = client.publicField
        noncanonical[0] = 0xff
        noncanonical[1] |= 0x0f
        XCTAssertThrowsError(try MLKEM768X25519.respond(to: noncanonical))
        var lowOrder = client.publicField
        lowOrder.replaceSubrange(1184..<1216, with: Data(repeating: 0, count: 32))
        XCTAssertThrowsError(try MLKEM768X25519.respond(to: lowOrder))
        for length in [0, 1119, 1121] {
            let fresh = try MLKEM768X25519.Client()
            XCTAssertThrowsError(try fresh.finish(serverField: Data(repeating: 0, count: length)))
            XCTAssertThrowsError(try fresh.finish(serverField: Data(repeating: 0, count: 1120)))
        }
        let server = try MLKEM768X25519.respond(to: client.publicField)
        var badReply = server.publicField
        badReply.replaceSubrange(1088..<1120, with: Data(repeating: 0, count: 32))
        XCTAssertThrowsError(try client.finish(serverField: badReply))
    }
}
#endif
