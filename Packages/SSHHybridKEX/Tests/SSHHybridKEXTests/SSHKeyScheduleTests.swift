import Foundation
import XCTest
@testable import SSHHybridKEX

#if canImport(CryptoKit)
final class SSHKeyScheduleTests: XCTestCase {
    private struct Vector: Decodable {
        let h: String
        let session_id: String
        let keys: [String: String]
        let mpint_h: String
    }

    private func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
    private func bytes(_ text: String) -> Data { Data(text.utf8) }

    func testSyntheticRFCVectorsAndRekey() throws {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "vectors", withExtension: "json"))
        let vectors = try JSONDecoder().decode([String: Vector].self, from: Data(contentsOf: url))
        let transcript = SSHKeySchedule.Transcript(
            clientVersion: bytes("SSH-2.0-client"), serverVersion: bytes("SSH-2.0-server"),
            clientKexInit: Data([20]) + bytes("client-kexinit"),
            serverKexInit: Data([20]) + bytes("server-kexinit"),
            hostKey: Data([0, 0, 0, 11]) + bytes("ssh-ed25519host-key"),
            clientField: Data((0..<1216).map { UInt8(($0 * 7 + 3) % 256) }),
            serverField: Data((0..<1120).map { UInt8(($0 * 11 + 5) % 256) }))
        for (name, first) in [("leading_zero", UInt8(0)), ("high_bit", UInt8(0x80))] {
            let vector = try XCTUnwrap(vectors[name])
            let secret = Data([first] + Array(1..<32).map(UInt8.init))
            let h = try SSHKeySchedule.exchangeHash(transcript: transcript, sharedSecret: secret)
            XCTAssertEqual(hex(h), vector.h)
            XCTAssertNotEqual(hex(h), vector.mpint_h)
            let session = name == "high_bit" ? Data((32..<64).map(UInt8.init)) : nil
            XCTAssertEqual(hex(session ?? h), vector.session_id)
            for key in SSHKeySchedule.Key.allCases {
                let result = try SSHKeySchedule.derive(key: key, length: 64, sharedSecret: secret,
                                                       exchangeHash: h, sessionID: session)
                XCTAssertEqual(hex(result), vector.keys[String(UnicodeScalar(key.rawValue))])
                XCTAssertEqual(try SSHKeySchedule.derive(key: key, length: 17, sharedSecret: secret,
                                                          exchangeHash: h, sessionID: session), result.prefix(17))
            }
            if session != nil {
                XCTAssertNotEqual(try SSHKeySchedule.derive(key: .clientIV, length: 32, sharedSecret: secret, exchangeHash: h),
                                  try SSHKeySchedule.derive(key: .clientIV, length: 32, sharedSecret: secret, exchangeHash: h, sessionID: session))
            }
        }
    }

    func testInvalidLengths() throws {
        let k = Data(repeating: 0, count: 32)
        XCTAssertThrowsError(try SSHKeySchedule.derive(key: .clientIV, length: -1, sharedSecret: k, exchangeHash: k))
        XCTAssertThrowsError(try SSHKeySchedule.derive(key: .clientIV, length: 1, sharedSecret: k, exchangeHash: k, sessionID: Data()))
        XCTAssertEqual(try SSHKeySchedule.derive(key: .clientIV, length: 0, sharedSecret: k, exchangeHash: k), Data())
        XCTAssertEqual(try SSHKeySchedule.derive(key: .clientIV, length: 32, sharedSecret: k, exchangeHash: k, sessionID: Data(repeating: 1, count: 64)).count, 32)
    }
}
#endif
