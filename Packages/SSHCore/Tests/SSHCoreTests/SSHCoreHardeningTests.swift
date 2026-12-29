import Foundation
@preconcurrency import NIOSSH
@testable import SSHCore
import XCTest

/// Issue #47 low-severity hardening: key-file allocation caps, bcrypt round cap
/// and a key that cannot be used never degrading to `none` authentication.
final class SSHCoreHardeningTests: XCTestCase {
    // MARK: - Fixture

    private func sshString(_ value: Data) -> Data {
        var data = Data()
        data.append(uint32(UInt32(value.count)))
        data.append(value)
        return data
    }

    private func uint32(_ value: UInt32) -> Data {
        Data([UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)])
    }

    private func armoured(_ raw: Data) -> Data {
        Data("-----BEGIN OPENSSH PRIVATE KEY-----\n\(raw.base64EncodedString())\n-----END OPENSSH PRIVATE KEY-----\n".utf8)
    }

    /// An openssh-key-v1 file with attacker-controlled key count and KDF options.
    private func keyFile(
        cipher: String = "none",
        kdf: String = "none",
        kdfOptions: Data = Data(),
        keyCount: UInt32 = 1,
        publicKeysWritten: Int = 1
    ) -> Data {
        var raw = Data("openssh-key-v1".utf8)
        raw.append(0)
        raw.append(sshString(Data(cipher.utf8)))
        raw.append(sshString(Data(kdf.utf8)))
        raw.append(sshString(kdfOptions))
        raw.append(uint32(keyCount))
        for _ in 0..<publicKeysWritten {
            raw.append(sshString(sshString(Data("ssh-ed25519".utf8))))
        }
        raw.append(sshString(Data(repeating: 0, count: 64)))
        return armoured(raw)
    }

    private func bcryptOptions(rounds: UInt32) -> Data {
        sshString(Data(repeating: 7, count: 16)) + uint32(rounds)
    }

    // MARK: - 1. Key count

    func testHugeKeyCountIsRejectedWithoutAllocating() {
        let file = keyFile(keyCount: UInt32.max, publicKeysWritten: 1)
        XCTAssertThrowsError(try OpenSSHPrivateKeyParser.publicKeyInfo(file)) {
            XCTAssertEqual($0 as? OpenSSHKeyParserError, .invalidFormat)
        }
        XCTAssertThrowsError(try OpenSSHPrivateKeyParser.isEncrypted(file)) {
            XCTAssertEqual($0 as? OpenSSHKeyParserError, .invalidFormat)
        }
        XCTAssertThrowsError(try OpenSSHPrivateKeyParser.parse(file, passphrase: nil)) {
            XCTAssertEqual($0 as? OpenSSHKeyParserError, .invalidFormat)
        }
    }

    func testMoreThanOneKeyIsRejectedAtTheHeader() {
        let file = keyFile(keyCount: 2, publicKeysWritten: 2)
        XCTAssertThrowsError(try OpenSSHPrivateKeyParser.isEncrypted(file)) {
            XCTAssertEqual($0 as? OpenSSHKeyParserError, .invalidFormat)
        }
    }

    // MARK: - 2. bcrypt rounds

    func testBcryptRejectsRoundsAboveTheCap() {
        XCTAssertThrowsError(
            try BcryptKDF.deriveKey(
                password: Data("p".utf8),
                salt: Data(repeating: 1, count: 16),
                rounds: BcryptKDF.maximumRounds + 1,
                length: 48
            )
        ) {
            guard case BcryptKDFError.tooManyRounds = $0 else { return XCTFail("\($0)") }
        }
    }

    func testCraftedKeyWithHugeRoundsFailsFastInsteadOfDerivingForever() {
        let file = keyFile(cipher: "aes256-ctr", kdf: "bcrypt", kdfOptions: bcryptOptions(rounds: UInt32.max))
        let started = Date()
        XCTAssertThrowsError(try OpenSSHPrivateKeyParser.parse(file, passphrase: "x")) {
            XCTAssertEqual($0 as? OpenSSHKeyParserError, .unsupportedKDFRounds)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testZeroRoundsAreRejected() {
        let file = keyFile(cipher: "aes256-ctr", kdf: "bcrypt", kdfOptions: bcryptOptions(rounds: 0))
        XCTAssertThrowsError(try OpenSSHPrivateKeyParser.parse(file, passphrase: "x")) {
            XCTAssertEqual($0 as? OpenSSHKeyParserError, .unsupportedKDFRounds)
        }
    }

    // MARK: - 3. A bad key never falls back to none

    private let host = SSHHost(hostname: "127.0.0.1", port: 9, username: "u")

    func testUnparseableKeyFailsResolutionInsteadOfFallingBackToNone() async {
        let garbage = SSHKeyMaterial(keyData: Data("not a key".utf8))
        do {
            _ = try await resolveAuthentication(for: host, auth: .keys([garbage]))
            XCTFail("A key that cannot be parsed must fail authentication")
        } catch SSHCoreError.invalidKey {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testKeysThenPasswordFallsBackToPasswordWhenNoKeyIsUsable() async throws {
        let garbage = SSHKeyMaterial(keyData: Data("not a key".utf8))
        let resolved = try await resolveAuthentication(
            for: host,
            auth: .keysThenPassword(keys: [garbage, SSHKeyMaterial()], password: "pw")
        )
        guard case .password = resolved.kind else { return XCTFail("expected password fallback, got \(resolved.kind)") }
        XCTAssertEqual(resolved.skippedKeys.count, 2)
    }

    func testKeysThenPasswordNeverFallsBackToNone() async throws {
        let resolved = try await resolveAuthentication(
            for: host,
            auth: .keysThenPassword(keys: [SSHKeyMaterial(keyData: Data("junk".utf8))], password: "")
        )
        if case .none = resolved.kind { XCTFail("must not become none") }
    }

    func testBadKeyIsDroppedWhenAnotherKeyIsUsable() async throws {
        let good = SSHKeyMaterial(privateKey: NIOSSHPrivateKey(ed25519Key: .init()))
        let bad = SSHKeyMaterial(keyData: Data("junk".utf8))
        for materials in [[bad, good], [good, bad]] {
            let resolved = try await resolveAuthentication(for: host, auth: .keys(materials))
            guard case .keys(let offers) = resolved.kind else { return XCTFail("expected keys") }
            XCTAssertEqual(offers.count, 1)
            XCTAssertEqual(resolved.skippedKeys.count, 1)
        }
        let combined = try await resolveAuthentication(
            for: host,
            auth: .keysThenPassword(keys: [bad, good], password: "pw")
        )
        guard case .keysThenPassword(let offers, _, _) = combined.kind else { return XCTFail("expected keysThenPassword") }
        XCTAssertEqual(offers.count, 1)
        XCTAssertEqual(combined.skippedKeys.count, 1)
    }

    func testKeyMaterialWithNoDataFailsResolution() async {
        do {
            _ = try await resolveAuthentication(for: host, auth: .keys([SSHKeyMaterial()]))
            XCTFail("Empty key material must not become none authentication")
        } catch SSHCoreError.invalidKey {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testAllBadKeysFailResolution() async {
        let materials = [SSHKeyMaterial(keyData: Data("junk".utf8)), SSHKeyMaterial()]
        do {
            _ = try await resolveAuthentication(for: host, auth: .keys(materials))
            XCTFail("expected failure")
        } catch SSHCoreError.invalidKey {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }

    func testExplicitNoneAndEmptyKeyListStillResolve() async throws {
        let none = try await resolveAuthentication(for: host, auth: .none)
        guard case .none = none.kind else { return XCTFail("expected none") }
        let empty = try await resolveAuthentication(for: host, auth: .keys([]))
        guard case .none = empty.kind else { return XCTFail("expected none") }
    }

    func testOpenShellWithBadKeyReportsTheKeyErrorBeforeConnecting() async {
        let client = SSHClient()
        addTeardownBlock { try? await client.shutdown() }
        do {
            _ = try await client.openShell(
                on: host,
                auth: .keys([SSHKeyMaterial(keyData: Data("not a key".utf8))]),
                timeouts: SSHConnectionTimeouts(transportConnect: 1, interactiveHandshake: 1, shellChannelOpen: 1)
            )
            XCTFail("openShell must fail")
        } catch SSHCoreError.invalidKey {
        } catch {
            XCTFail("Expected invalidKey, got \(error)")
        }
    }

    /// Decrypting a key can take seconds and cannot be interrupted, so the caller must not wait for it.
    func testACancelledCallerDoesNotWaitForTheKey() async throws {
        let work = BlockedWork()
        defer { work.finish() }
        let returned = XCTestExpectation(description: "The caller returns while key work is held")
        let task = Task {
            defer { returned.fulfill() }
            return try await runOffEventLoop { work.run() }
        }
        let began = try await waitUntil { work.hasBegun }
        XCTAssertTrue(began)

        task.cancel()
        let result = await XCTWaiter.fulfillment(of: [returned], timeout: 2)
        XCTAssertEqual(result, .completed)
        work.finish()

        do {
            _ = try await task.value
            XCTFail("the work goes on, but nobody waits for it")
        } catch is CancellationError {
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}

/// Work that has begun and goes on until `finish()`, or for ten seconds if that never comes.
private final class BlockedWork: @unchecked Sendable {
    private let lock = NSLock()
    private let mayEnd = DispatchSemaphore(value: 0)
    private var begun = false
    var hasBegun: Bool { lock.withLock { begun } }

    func run() {
        lock.withLock { begun = true }
        _ = mayEnd.wait(timeout: .now() + 10)
    }

    func finish() { mayEnd.signal() }
}
