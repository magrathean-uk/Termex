import Foundation
import SSHCore
import XCTest
@testable import Termex

final class OpenSSHPublicKeyParserHardeningTests: XCTestCase {
    private let certificateType = "ssh-ed25519-cert-v01@openssh.com"

    func testPublicKeyParserRejectsOversizedBase64Payload() {
        let oversizedPayload = String(repeating: "A", count: 300_000)

        XCTAssertNil(OpenSSHPublicKeyParser.parse("ssh-ed25519 \(oversizedPayload) oversized"))
    }

    func testCertificateParserRejectsMalformedWirePayloads() {
        let malformedPayloads = [
            Data(),
            Data([0x00, 0x00, 0x00]),
            Data([0xff, 0xff, 0xff, 0xff]),
            sshString(certificateType) + Data([0xff, 0xff, 0xff, 0xff]),
            sshString("ssh-ed25519") + Data(repeating: 0, count: 32),
        ]

        for payload in malformedPayloads {
            XCTAssertNil(
                OpenSSHPublicKeyParser.parseCertificate(authorizedKeyLine(payload)),
                "payload length \(payload.count) should not parse"
            )
        }
    }

    func testRSACertificateIsNamedAsUnsupported() {
        let type = "ssh-rsa-cert-v01@openssh.com"
        let line = "\(type) \(sshString(type).base64EncodedString()) user@example.com"

        XCTAssertEqual(OpenSSHPublicKeyParser.unsupportedCertificateType(line), type)
        XCTAssertNil(OpenSSHPublicKeyParser.unsupportedCertificateType(authorizedKeyLine(Data())))
        XCTAssertNil(OpenSSHPublicKeyParser.unsupportedCertificateType("ssh-rsa \(sshString("ssh-rsa").base64EncodedString())"))
        XCTAssertTrue(UserFacingMessage.certificateImport(UnsupportedCertificateTypeError(type: type)).contains(type))
    }

    func testInstallableKeyComesFromTheUnlockedPrivateKey() throws {
        let keyData = Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8)
        func read(_ passphrase: String?) throws -> InstallablePublicKey {
            try InstallablePublicKey(keyData: keyData, passphrase: passphrase, comment: "deploy\nssh-ed25519 AAAA")
        }

        XCTAssertThrowsError(try read(nil)) {
            XCTAssertEqual($0 as? OpenSSHKeyParserError, .encryptedKeyUnsupported)
        }
        XCTAssertThrowsError(try read("wrong")) {
            XCTAssertEqual($0 as? OpenSSHKeyFileError, .wrongPassphrase)
            XCTAssertEqual(UserFacingMessage.keyImport($0), "The passphrase did not unlock this key.")
        }
        XCTAssertThrowsError(try InstallablePublicKey(keyData: nil, passphrase: nil, comment: "")) {
            XCTAssertEqual($0 as? InstallablePublicKey.ReadError, .privateKeyMissing)
        }

        let key = try read("fixture-pass")
        let publicKey = try OpenSSHPrivateKeyParser.publicKeyInfo(keyData).data
        XCTAssertEqual(key.line, "ssh-ed25519 \(publicKey.base64EncodedString()) deploy ssh-ed25519 AAAA")
        XCTAssertEqual(key.fingerprint, OpenSSHPublicKeyParser.fingerprint(for: publicKey))
    }

    private func authorizedKeyLine(_ payload: Data) -> String {
        "\(certificateType) \(payload.base64EncodedString()) malformed"
    }

    private func sshString(_ value: String) -> Data {
        var data = Data()
        let bytes = Array(value.utf8)
        data.append(UInt8((bytes.count >> 24) & 0xff))
        data.append(UInt8((bytes.count >> 16) & 0xff))
        data.append(UInt8((bytes.count >> 8) & 0xff))
        data.append(UInt8(bytes.count & 0xff))
        data.append(contentsOf: bytes)
        return data
    }
}
