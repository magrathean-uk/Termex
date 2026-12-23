import XCTest
import Crypto
import NIOCore
import NIOEmbedded
@testable import SSHCore
@preconcurrency import NIOSSH

final class OpenSSHKeyParserTests: XCTestCase {
    private let encryptedPassphrase = "passphrase"

    private let unencryptedRSAPrivateKey = """
-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQAAAAAAAAABAAABFwAAAAdzc2gtcn
NhAAAAAwEAAQAAAQEAmeXOq5hnDRZlFRwne798eCRsClxWBqS/hFnj9bNh+Fy+UM4q18g5
iozKaeUNg/ZWhIuwGZTZuYVoKi0U/vtmOpZxEC7EXOtGi9zQEqBCE0Cm62VlhTOyalMLmx
udbO/aA05VwXPD3tgTs7bzLtdBb/wKISbhuHrpqoWfPgbcZrZJu3qHRL5B1LsuibbeT6s7
ME/nTFVPNKOzRJni0JkDXGwtNrXksnBthyPSoqkS5x1/o01LgmOOBj+OQSGZ9cSXtvq662
IqWSDIyrOEWBcctcI74lBjhEig1mSfk8up0RFCXih9kNtNRLn2YB122Rsmrvadn+fpFdnp
TGO+OUZXdwAAA8C+1lJnvtZSZwAAAAdzc2gtcnNhAAABAQCZ5c6rmGcNFmUVHCd7v3x4JG
wKXFYGpL+EWeP1s2H4XL5QzirXyDmKjMpp5Q2D9laEi7AZlNm5hWgqLRT++2Y6lnEQLsRc
60aL3NASoEITQKbrZWWFM7JqUwubG51s79oDTlXBc8Pe2BOztvMu10Fv/AohJuG4eumqhZ
8+Btxmtkm7eodEvkHUuy6Jtt5PqzswT+dMVU80o7NEmeLQmQNcbC02teSycG2HI9KiqRLn
HX+jTUuCY44GP45BIZn1xJe2+rrrYipZIMjKs4RYFxy1wjviUGOESKDWZJ+Ty6nREUJeKH
2Q201EufZgHXbZGyau9p2f5+kV2elMY745Rld3AAAAAwEAAQAAAQA7NEk5gjvCsSbZ5Cbc
WGIN5hUaN0Nw8tgqllo4H3ZFEYi1lVquAH0Ca/9ClbeJWK8X9pUcgkLwN/5Gm2lEXnqJd2
6vhw5LoMdW7u+s+rHwriKI1E0l3Sl59dC1Lv509iCsvOoIrfxgMkgCDxOmpXCrIA7Vihuz
2LUjwJvuRL1tVYJ2mzG0ERQgzY9cysTw3VYQVkpsMVDFEu8/sGMuIc6i9kmoCG03EDX2WF
vljkUWYbnSZAwwv5A1NeWv5VCe0M6/DbzcmIY1HDNZL1BTVQhIydDS3j+dc0Ob58prT/8t
sxb+xRSu2vNkGP+w1+NHoUetF/y2r+JnH7FjOtuYb6ZBAAAAgDh4mMf2yuf6yNwz/G79eO
nPSF0J7Sm/693diNzoQuIrRxg5PyDL5m8gza8LIEbdZ+EM4pTb1+40L6yxnBRnG4gUl74u
Lymhw0/4nc6k9+esDfMwi46vkyUdZJIP0OwXX7M941hajGdHPvMK/6Y5D2UnULRV7E+5lh
M6KGxdMId4AAAAgQDIGSOBKxjwk6UgUEg1NhEwUScguuS1rZWf45MElf0fHC/ywOSW58bD
B1KhZs5IS4EqVM/ApzjWFn4UsBb42xrcGNFucHBC2PwLOmUCUfD6XMnFCxD5cOi9Nb8d6h
a4aVNiiSt/CYZ+TUIkgf6B8Cmy2pCKoPclqrJo3pVy9oQKyQAAAIEAxORx/UtKViZNqBfH
6n6ruJuxda1i0j5GXZj/sMuOUXVZ3xeb4bgBd2tnka0mbnHJ5t8k5JvEuRtGN8BJnmwVL5
OjEKuhAp177/6CpJoEOVurpM+KSMYilunCueJM5rTENAzAr4gwHBr2TIIMuBKb7E/fnke3
r/lJnRLn2mWyMD8AAAAEdGVzdAECAwQFBgc=
-----END OPENSSH PRIVATE KEY-----
"""

    private let encryptedRSAPrivateKey = """
-----BEGIN OPENSSH PRIVATE KEY-----
b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0AAAAGAAAABCepJJYxt
Y7yMT5KmQVxA4TAAAABAAAAAEAAAEXAAAAB3NzaC1yc2EAAAADAQABAAABAQD0xHGKOKYP
ra2XNht/rdtI45vtvb9LirgG0EZX0OfsMp8lwfxYZeHKNcPWw1mtPGh63KtF+RAeRafxI2
yx5kmowm33PpwFxCXImmUZfifBPVKygkYyvJOjMNnuOkSUQ93CZKsjEbmHWysDuvmkpKOB
jqkb/CKkQ5W4Xl4iWO/sCjoKU18FtdjQMuu8MD/rJfOUAiQLqYUTjrZIwV8D/IoVoUJWDn
8p2vNT1kgTEhYLTZiQOZXS4AGcTv5cPHCdWB5xymwjz2sLlNy6+i9YRq4UsPK3Ysrx8Ema
KQYJ/c0a2sMMGLPyEWQ47ggfg3Yg+SLvEoel+me8SNbD+1/aidjZAAADwO7R8EiwYkTE2j
XFuE3MAvfpB874qKp4gvYbrzqdr95yxSp0/qvMkUTPQEnJEXkXyxu5G63+Ouu/lndoJkm6
u8B3Um9rXc6V9gscD0FFoWkHYL8IdopsJeto6RQdw0YVINdzr4IVvtj6NOV5Rh//sWpuXl
B9HiwTKbOkfGPJu8nT3XqwyezBwkv18vzonCYpIPgJkt2c0Cwf00TEPIvN61K933qMzqN4
qL4ZObkkDqruulziIq2zpfUqYfGtPZ9Bu29cVcp+k/E3jkurnY7wxMnTB08vz80/xUzyrQ
Jgcgk6ReImbnoNysMhT3s1tIj+mIgGrxA1HUAuA+d/oqwOSp1DjLkQ0UMrl7u+9zul2HFj
EbPs1kzizlysRHJwjdU+Wap7bmIXW8qYFI3XqfwG67IdEsUSe9qlakE776klYgm/LADZ4F
6DxDl70b/aetDuIGkW/BPJizdFc55Rkoq1b5XTVU4FeR+WIySsY71TeyoXiwKoe9eh4vYf
lVlHzFMk/dRsc/Lst6RLG6PnXo70hLJM9JNa/Gk9+C6UDmSwl2olfEPoFATSrfamyPAcYt
a55w1vcwSsu9cJgl6UOrY168uGbhv8ot6uzfGZmdVMjgoELCuVypvt8McnMIqWOJq2xmKP
O0sbod1FxmyBi4wfnRRA9Bdh3yVk07Rre7Vrwf9UX7dbjIYje6PcewsiKXqUA7SZ3noqW6
3VgXy5InsbRej21rN572FsJsl80ugvYiUxLT7a9sWK/lpl7NSe3nVSYT5e8db0CkPiUKpi
267XoQD9oXjQtkC8f8x5H8cylNscbR7zE17FuBAjHkBcZ2w+ghnf7O7lC0KTSAjq2zGWxb
1WXjBNaJe8rmXVfPw5fNjW14GRFR/20dNFGBGdmW3Y60Rp5YjThZKJ2UX+nqrLxzW3yPHU
t5EHcqkvIgiw7bDwNnFrNkmmVxhengzDD/+Sy50Ozl/5ueFR+3W23TGPC3R+5h7oFcO3se
OpV+aJMeCmWK52giuWEQRN49lLwdpPBgNOMA4gqrEgsCCy7fVv5dRtqDXm0tmVjB6ggzdI
kXoqiIIZ9QxHsAgA70RSFbfMhQaKzL7C6CWYAEOVBLKh5yIKnytRx75iTrXNzl9C2ZFvnR
I5MHCRdfTTtaZNvVW0h5VP85BrlutgvzFYX98kZTrwRDJVrcXZcRt+O2qtPXAGLYDZvfe1
1iaWJosKwHtxdUPd3FQHnTKftaQljGwfE+k98Lji0UMoiY4RC+VZtMRMrJpEpFSElVa7G7
z00jQkHg==
-----END OPENSSH PRIVATE KEY-----
"""

    private let unencryptedPublicKeyLine = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQCZ5c6rmGcNFmUVHCd7v3x4JGwKXFYGpL+EWeP1s2H4XL5QzirXyDmKjMpp5Q2D9laEi7AZlNm5hWgqLRT++2Y6lnEQLsRc60aL3NASoEITQKbrZWWFM7JqUwubG51s79oDTlXBc8Pe2BOztvMu10Fv/AohJuG4eumqhZ8+Btxmtkm7eodEvkHUuy6Jtt5PqzswT+dMVU80o7NEmeLQmQNcbC02teSycG2HI9KiqRLnHX+jTUuCY44GP45BIZn1xJe2+rrrYipZIMjKs4RYFxy1wjviUGOESKDWZJ+Ty6nREUJeKH2Q201EufZgHXbZGyau9p2f5+kV2elMY745Rld3 test"
    private let encryptedPublicKeyLine = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABAQD0xHGKOKYPra2XNht/rdtI45vtvb9LirgG0EZX0OfsMp8lwfxYZeHKNcPWw1mtPGh63KtF+RAeRafxI2yx5kmowm33PpwFxCXImmUZfifBPVKygkYyvJOjMNnuOkSUQ93CZKsjEbmHWysDuvmkpKOBjqkb/CKkQ5W4Xl4iWO/sCjoKU18FtdjQMuu8MD/rJfOUAiQLqYUTjrZIwV8D/IoVoUJWDn8p2vNT1kgTEhYLTZiQOZXS4AGcTv5cPHCdWB5xymwjz2sLlNy6+i9YRq4UsPK3Ysrx8EmaKQYJ/c0a2sMMGLPyEWQ47ggfg3Yg+SLvEoel+me8SNbD+1/aidjZ test"

    override class func setUp() {
        super.setUp()
        RSAKeySupport.registerAlgorithms()
    }

    func testEncryptedKeyRequiresPassphrase() throws {
        let keyData = Data(encryptedRSAPrivateKey.utf8)
        XCTAssertTrue(try OpenSSHPrivateKeyParser.isEncrypted(keyData))

        XCTAssertThrowsError(try OpenSSHPrivateKeyParser.parse(keyData, passphrase: nil)) { error in
            guard let parserError = error as? OpenSSHKeyParserError else {
                return XCTFail("Unexpected error type: \(error)")
            }
            if case .encryptedKeyUnsupported = parserError {
                return
            }
            XCTFail("Unexpected error: \(parserError)")
        }

        XCTAssertThrowsError(try OpenSSHPrivateKeyParser.parse(keyData, passphrase: "wrong"))

        let privateKey = try OpenSSHPrivateKeyParser.parse(keyData, passphrase: encryptedPassphrase)
        let derivedLine = String(openSSHPublicKey: privateKey.publicKey)
        guard let derivedInfo = parsePublicKeyLine(derivedLine) else {
            return XCTFail("Failed to parse derived public key line.")
        }

        let headerInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(keyData)
        XCTAssertEqual(derivedInfo.type, headerInfo.type)
        XCTAssertEqual(derivedInfo.data, headerInfo.data)
    }

    func testEncryptedKeyPublicKeyInfoMatchesHeader() throws {
        let headerInfo = try OpenSSHPrivateKeyParser.publicKeyInfo(encryptedRSAPrivateKey)
        guard let parsedInfo = parsePublicKeyLine(encryptedPublicKeyLine) else {
            return XCTFail("Failed to parse encrypted public key line.")
        }
        XCTAssertEqual(headerInfo.type, parsedInfo.type)
        XCTAssertEqual(headerInfo.data, parsedInfo.data)
    }

    func testRSASignatureVerifies() throws {
        let keyData = Data(unencryptedRSAPrivateKey.utf8)
        let privateKey = try OpenSSHPrivateKeyParser.parse(keyData, passphrase: nil)
        let message = Data("sshcore-signature-test".utf8)
        let digest = SHA256.hash(data: message)
        let signature = try privateKey.sign(digest: digest)
        XCTAssertTrue(privateKey.publicKey.isValidSignature(signature, for: digest))
    }

    /// Servers count every variant of an RSA key as a login attempt.
    func testFirstVariantOfEveryKeyIsOfferedBeforeThePasswordAndTheOtherVariants() async throws {
        let firstKey = Data(unencryptedRSAPrivateKey.utf8)
        let secondKey = Data(encryptedRSAPrivateKey.utf8)
        let host = SSHHost(hostname: "127.0.0.1", port: 9, username: "u")
        let resolved = try await resolveAuthentication(
            for: host,
            auth: .keysThenPassword(
                keys: [SSHKeyMaterial(keyData: firstKey), SSHKeyMaterial(keyData: secondKey, passphrase: encryptedPassphrase)],
                password: "pw"
            )
        )
        let first = try OpenSSHPrivateKeyParser.parseKeyVariants(firstKey, passphrase: nil).map(\.publicKey)
        let second = try OpenSSHPrivateKeyParser.parseKeyVariants(secondKey, passphrase: encryptedPassphrase).map(\.publicKey)
        XCTAssertEqual(first.count, 3)
        XCTAssertEqual(second.count, 3)

        let withPassword = try offers(for: host, resolved: resolved, methods: [.publicKey, .password], count: 7)
        XCTAssertEqual(withPassword, [first[0], second[0], nil, first[1], first[2], second[1], second[2]])

        let keysOnly = try offers(for: host, resolved: resolved, methods: .publicKey, count: 6)
        XCTAssertEqual(keysOnly, [first[0], second[0], first[1], first[2], second[1], second[2]])
    }

    /// The offers for a server that rejects each one; nil stands for the password.
    private func offers(
        for host: SSHHost,
        resolved: ResolvedAuthentication,
        methods: NIOSSHAvailableUserAuthenticationMethods,
        count: Int
    ) throws -> [NIOSSHPublicKey?] {
        let loop = EmbeddedEventLoop()
        let delegate = makeAuthDelegate(for: host, resolved: resolved, onRejection: {}, onExhausted: {})
        var offers: [NIOSSHPublicKey?] = []
        for _ in 0..<count {
            let promise = loop.makePromise(of: NIOSSHUserAuthenticationOffer?.self)
            delegate.nextAuthenticationType(availableMethods: methods, nextChallengePromise: promise)
            loop.run()
            switch try XCTUnwrap(try promise.futureResult.wait()).offer {
            case .privateKey(let key):
                offers.append(key.publicKey)
            case .password:
                offers.append(nil)
            default:
                XCTFail("unexpected offer")
            }
        }
        return offers
    }

    func testSecurityKeyInfoParsesEd25519KeyHandleAndApplication() throws {
        let publicKey = Data((0..<32).map(UInt8.init))
        let keyHandle = Data("opaque-key-handle".utf8)
        let text = makeSecurityKeyFixture(
            type: "sk-ssh-ed25519@openssh.com",
            publicFields: [
                .string(publicKey),
                .string(Data("ssh:".utf8)),
            ],
            privateFields: [
                .string(publicKey),
                .string(Data("ssh:".utf8)),
                .byte(0x01),
                .string(keyHandle),
                .string(Data()),
            ]
        )

        let info = try OpenSSHPrivateKeyParser.securityKeyInfo(text, passphrase: nil)

        XCTAssertEqual(info.type, "sk-ssh-ed25519@openssh.com")
        XCTAssertEqual(info.publicKey, publicKey)
        XCTAssertEqual(info.application, "ssh:")
        XCTAssertEqual(info.flags, 0x01)
        XCTAssertEqual(info.keyHandle, keyHandle)
        XCTAssertNil(info.curveName)
    }

    func testSecurityKeyInfoParsesECDSAKeyHandleCurveAndApplication() throws {
        let publicKey = Data([0x04] + (0..<64).map(UInt8.init))
        let keyHandle = Data("ecdsa-key-handle".utf8)
        let text = makeSecurityKeyFixture(
            type: "sk-ecdsa-sha2-nistp256@openssh.com",
            publicFields: [
                .string(Data("nistp256".utf8)),
                .string(publicKey),
                .string(Data("ssh:termex".utf8)),
            ],
            privateFields: [
                .string(Data("nistp256".utf8)),
                .string(publicKey),
                .string(Data("ssh:termex".utf8)),
                .byte(0x05),
                .string(keyHandle),
                .string(Data("reserved".utf8)),
            ]
        )

        let info = try OpenSSHPrivateKeyParser.securityKeyInfo(Data(text.utf8), passphrase: nil)

        XCTAssertEqual(info.type, "sk-ecdsa-sha2-nistp256@openssh.com")
        XCTAssertEqual(info.curveName, "nistp256")
        XCTAssertEqual(info.publicKey, publicKey)
        XCTAssertEqual(info.application, "ssh:termex")
        XCTAssertEqual(info.flags, 0x05)
        XCTAssertEqual(info.keyHandle, keyHandle)
        XCTAssertEqual(info.reserved, Data("reserved".utf8))
    }

    func testSecurityKeyInfoRejectsNonSecurityKey() {
        XCTAssertThrowsError(try OpenSSHPrivateKeyParser.securityKeyInfo(unencryptedRSAPrivateKey, passphrase: nil)) { error in
            XCTAssertEqual(error as? OpenSSHKeyParserError, .invalidKeyType)
        }
    }

    func testSecurityKeySignRequestCopiesOpenSSHMetadata() throws {
        let flags: OpenSSHSecurityKeyFlags = [.userPresenceRequired, .userVerificationRequired]
        let info = OpenSSHSecurityKeyInfo(
            type: "sk-ssh-ed25519@openssh.com",
            publicKey: Data((0..<32).map(UInt8.init)),
            application: "ssh:termex",
            flags: flags.rawValue,
            keyHandle: Data("handle".utf8),
            reserved: Data()
        )
        let message = Data("ssh-auth-message".utf8)

        let request = try OpenSSHSecurityKeySignRequest(keyInfo: info, message: message)

        XCTAssertEqual(request.algorithm, .ed25519)
        XCTAssertEqual(request.application, "ssh:termex")
        XCTAssertEqual(request.keyHandle, Data("handle".utf8))
        XCTAssertEqual(request.flags, flags)
        XCTAssertEqual(request.message, message)
    }

    func testSecurityKeySignatureEncoderBuildsEd25519WireSignature() throws {
        let info = OpenSSHSecurityKeyInfo(
            type: "sk-ssh-ed25519@openssh.com",
            publicKey: Data((0..<32).map(UInt8.init)),
            application: "ssh:",
            flags: 0x01,
            keyHandle: Data("handle".utf8),
            reserved: Data()
        )
        let signature = Data(repeating: 0xab, count: 64)

        let wire = try OpenSSHSecurityKeySignatureEncoder.encode(
            keyInfo: info,
            signature: .ed25519(signature),
            flags: 0x01,
            counter: 42
        )

        var reader = SSHTestWireReader(data: wire)
        XCTAssertEqual(reader.readStringAsString(), "sk-ssh-ed25519@openssh.com")
        XCTAssertEqual(reader.readString(), signature)
        XCTAssertEqual(reader.readUInt8(), 0x01)
        XCTAssertEqual(reader.readUInt32(), 42)
    }

    func testSecurityKeySignatureEncoderBuildsECDSARawRSWireSignature() throws {
        let info = OpenSSHSecurityKeyInfo(
            type: "sk-ecdsa-sha2-nistp256@openssh.com",
            publicKey: Data([0x04] + (0..<64).map(UInt8.init)),
            application: "ssh:",
            flags: 0x01,
            keyHandle: Data("handle".utf8),
            reserved: Data(),
            curveName: "nistp256"
        )
        let rawRS = Data(
            [UInt8(0x80)]
                + Array(repeating: UInt8(0x01), count: 31)
                + Array(repeating: UInt8(0x02), count: 32)
        )

        let wire = try OpenSSHSecurityKeySignatureEncoder.encode(
            keyInfo: info,
            signature: .ecdsaP256RawRS(rawRS),
            flags: 0x05,
            counter: 7
        )

        var reader = SSHTestWireReader(data: wire)
        XCTAssertEqual(reader.readStringAsString(), "sk-ecdsa-sha2-nistp256@openssh.com")
        let encodedSignature = try XCTUnwrap(reader.readString())
        XCTAssertEqual(reader.readUInt8(), 0x05)
        XCTAssertEqual(reader.readUInt32(), 7)

        var signatureReader = SSHTestWireReader(data: encodedSignature)
        let r = try XCTUnwrap(signatureReader.readString())
        let s = try XCTUnwrap(signatureReader.readString())
        XCTAssertEqual(r.first, 0)
        XCTAssertEqual(r.dropFirst(), rawRS.prefix(32))
        XCTAssertEqual(s, rawRS.suffix(32))
    }

    func testSecurityKeyChallengeSignerDelegatesToProviderAndEncodesResponse() async throws {
        let info = OpenSSHSecurityKeyInfo(
            type: "sk-ssh-ed25519@openssh.com",
            publicKey: Data((0..<32).map(UInt8.init)),
            application: "ssh:termex",
            flags: OpenSSHSecurityKeyFlags.userPresenceRequired.rawValue,
            keyHandle: Data("provider-handle".utf8),
            reserved: Data()
        )
        let message = Data("auth-payload".utf8)
        let provider = ProbeSecurityKeySignProvider(
            response: OpenSSHSecurityKeySignResponse(
                signature: .ed25519(Data(repeating: 0xcd, count: 64)),
                flags: 0x01,
                counter: 9
            )
        )
        let signer = OpenSSHSecurityKeyChallengeSigner(keyInfo: info, provider: provider)

        let wire = try await signer.sign(message: message)
        let recordedRequest = await provider.recordedRequest()
        let request = try XCTUnwrap(recordedRequest)

        XCTAssertEqual(request.algorithm, .ed25519)
        XCTAssertEqual(request.application, "ssh:termex")
        XCTAssertEqual(request.keyHandle, Data("provider-handle".utf8))
        XCTAssertEqual(request.message, message)

        var reader = SSHTestWireReader(data: wire)
        XCTAssertEqual(reader.readStringAsString(), "sk-ssh-ed25519@openssh.com")
        XCTAssertEqual(reader.readString(), Data(repeating: 0xcd, count: 64))
        XCTAssertEqual(reader.readUInt8(), 0x01)
        XCTAssertEqual(reader.readUInt32(), 9)
    }

    func testSecurityKeyPrivateKeyBuildsNIOSSHCustomKey() throws {
        let publicKey = Data((0..<32).map(UInt8.init))
        let text = makeSecurityKeyFixture(
            type: "sk-ssh-ed25519@openssh.com",
            publicFields: [
                .string(publicKey),
                .string(Data("ssh:termex".utf8)),
            ],
            privateFields: [
                .string(publicKey),
                .string(Data("ssh:termex".utf8)),
                .byte(0x01),
                .string(Data("termex-sk-handle".utf8)),
                .string(Data()),
            ]
        )
        let provider = ProbeSecurityKeySignProvider(
            response: OpenSSHSecurityKeySignResponse(
                signature: .ed25519(Data(repeating: 0xee, count: 64)),
                flags: 0x01,
                counter: 15
            )
        )

        let privateKey = try OpenSSHPrivateKeyParser.securityKeyPrivateKey(
            Data(text.utf8),
            passphrase: nil,
            provider: provider
        )
        let publicLine = String(openSSHPublicKey: privateKey.publicKey)
        let parsedPublic = try XCTUnwrap(parsePublicKeyLine(publicLine))

        XCTAssertEqual(parsedPublic.type, "sk-ssh-ed25519@openssh.com")
        XCTAssertEqual(try OpenSSHPrivateKeyParser.publicKeyInfo(text).data, parsedPublic.data)
        XCTAssertNoThrow(try NIOSSHPublicKey(openSSHPublicKey: publicLine))
    }

    func testSecurityKeyPrivateKeySignsThroughProvider() async throws {
        let publicKey = Data((0..<32).map(UInt8.init))
        let keyHandle = Data("termex-sk-handle".utf8)
        let text = makeSecurityKeyFixture(
            type: "sk-ssh-ed25519@openssh.com",
            publicFields: [
                .string(publicKey),
                .string(Data("ssh:termex".utf8)),
            ],
            privateFields: [
                .string(publicKey),
                .string(Data("ssh:termex".utf8)),
                .byte(0x01),
                .string(keyHandle),
                .string(Data()),
            ]
        )
        let provider = ProbeSecurityKeySignProvider(
            response: OpenSSHSecurityKeySignResponse(
                signature: .ed25519(Data(repeating: 0xab, count: 64)),
                flags: 0x01,
                counter: 16
            )
        )
        let privateKey = try OpenSSHPrivateKeyParser.securityKeyPrivateKey(
            Data(text.utf8),
            passphrase: nil,
            provider: provider
        )
        let digest = SHA256.hash(data: Data("direct-yubi-auth".utf8))

        _ = try privateKey.sign(digest: digest)
        let recordedRequest = await provider.recordedRequest()
        let request = try XCTUnwrap(recordedRequest)

        XCTAssertEqual(request.algorithm, .ed25519)
        XCTAssertEqual(request.application, "ssh:termex")
        XCTAssertEqual(request.keyHandle, keyHandle)
        XCTAssertEqual(request.message, Data(digest))
    }

    private func parsePublicKeyLine(_ line: String) -> (type: String, data: Data)? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 2,
              let data = Data(base64Encoded: String(parts[1])) else {
            return nil
        }
        return (String(parts[0]), data)
    }

    fileprivate enum SSHFixtureField {
        case string(Data)
        case byte(UInt8)
    }

    private func makeSecurityKeyFixture(
        type: String,
        publicFields: [SSHFixtureField],
        privateFields: [SSHFixtureField]
    ) -> String {
        var publicBlob = Data()
        publicBlob.appendSSHString(Data(type.utf8))
        for field in publicFields {
            publicBlob.append(field)
        }

        var privateBlob = Data()
        privateBlob.appendUInt32(0x11223344)
        privateBlob.appendUInt32(0x11223344)
        privateBlob.appendSSHString(Data(type.utf8))
        for field in privateFields {
            privateBlob.append(field)
        }

        var raw = Data("openssh-key-v1".utf8)
        raw.append(0)
        raw.appendSSHString(Data("none".utf8))
        raw.appendSSHString(Data("none".utf8))
        raw.appendSSHString(Data())
        raw.appendUInt32(1)
        raw.appendSSHString(publicBlob)
        raw.appendSSHString(privateBlob)

        return """
        -----BEGIN OPENSSH PRIVATE KEY-----
        \(raw.base64EncodedString())
        -----END OPENSSH PRIVATE KEY-----
        """
    }
}

private actor ProbeSecurityKeySignProvider: OpenSSHSecurityKeySignProvider {
    private let response: OpenSSHSecurityKeySignResponse
    private var request: OpenSSHSecurityKeySignRequest?

    init(response: OpenSSHSecurityKeySignResponse) {
        self.response = response
    }

    func sign(_ request: OpenSSHSecurityKeySignRequest) async throws -> OpenSSHSecurityKeySignResponse {
        self.request = request
        return response
    }

    func recordedRequest() -> OpenSSHSecurityKeySignRequest? {
        request
    }
}

private struct SSHTestWireReader {
    private var buffer: ByteBuffer

    init(data: Data) {
        buffer = ByteBuffer(data: data)
    }

    mutating func readStringAsString() -> String? {
        guard let data = readString() else { return nil }
        return String(data: data, encoding: .utf8)
    }

    mutating func readString() -> Data? {
        guard let length = buffer.readInteger(as: UInt32.self) else { return nil }
        return buffer.readData(length: Int(length))
    }

    mutating func readUInt8() -> UInt8? {
        buffer.readInteger(as: UInt8.self)
    }

    mutating func readUInt32() -> UInt32? {
        buffer.readInteger(as: UInt32.self)
    }
}

private extension Data {
    mutating func append(_ field: OpenSSHKeyParserTests.SSHFixtureField) {
        switch field {
        case .string(let value):
            appendSSHString(value)
        case .byte(let value):
            append(value)
        }
    }

    mutating func appendSSHString(_ value: Data) {
        appendUInt32(UInt32(value.count))
        append(value)
    }

    mutating func appendUInt32(_ value: UInt32) {
        append(UInt8((value >> 24) & 0xff))
        append(UInt8((value >> 16) & 0xff))
        append(UInt8((value >> 8) & 0xff))
        append(UInt8(value & 0xff))
    }
}
