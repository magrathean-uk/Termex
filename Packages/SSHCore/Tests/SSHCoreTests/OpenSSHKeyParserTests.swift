import XCTest
import Crypto
import SSHCore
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

    private func parsePublicKeyLine(_ line: String) -> (type: String, data: Data)? {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count >= 2,
              let data = Data(base64Encoded: String(parts[1])) else {
            return nil
        }
        return (String(parts[0]), data)
    }
}
