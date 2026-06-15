import Foundation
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
