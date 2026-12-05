import Foundation
import XCTest
#if canImport(CryptoKit)
import CryptoKit
#endif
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
            let secret = SymmetricKey(data: Data([first] + Array(1..<32).map(UInt8.init)))
            let h = Data(try SSHKeySchedule.exchangeHash(transcript: transcript, sharedSecret: secret))
            XCTAssertEqual(hex(h), vector.h)
            XCTAssertNotEqual(hex(h), vector.mpint_h)
            let session = name == "high_bit" ? Data((32..<64).map(UInt8.init)) : nil
            XCTAssertEqual(hex(session ?? h), vector.session_id)
            let schedule = try SSHKeySchedule.Derivation(sharedSecret: secret, exchangeHash: h, sessionID: session)
            for key in SSHKeySchedule.Key.allCases {
                let result = try schedule.derive(key: key, length: 64).withUnsafeBytes { Data($0) }
                XCTAssertEqual(hex(result), vector.keys[String(UnicodeScalar(key.rawValue))])
                XCTAssertEqual(try schedule.derive(key: key, length: 17).withUnsafeBytes { Data($0) }, result.prefix(17))
            }
            if session != nil {
                let initial = try SSHKeySchedule.Derivation(sharedSecret: secret, exchangeHash: h)
                XCTAssertNotEqual(try initial.derive(key: .clientIV, length: 32), try schedule.derive(key: .clientIV, length: 32))
            }
        }
    }

    func testInvalidLengths() throws {
        let k = SymmetricKey(data: Data(repeating: 0, count: 32))
        let h = Data(repeating: 0, count: 32)
        let schedule = try SSHKeySchedule.Derivation(sharedSecret: k, exchangeHash: h)
        XCTAssertThrowsError(try schedule.derive(key: .clientIV, length: -1))
        XCTAssertThrowsError(try SSHKeySchedule.Derivation(sharedSecret: k, exchangeHash: h, sessionID: Data()))
        XCTAssertEqual(try schedule.derive(key: .clientIV, length: 0).bitCount, 0)
        XCTAssertEqual(try SSHKeySchedule.Derivation(sharedSecret: k, exchangeHash: h, sessionID: Data(repeating: 1, count: 64)).derive(key: .clientIV, length: 32).bitCount, 256)
    }
}
#endif
