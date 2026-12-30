import Foundation
import SwiftData
import XCTest
@testable import Termex

/// A stored host key decides at connect: no DNS record, failed lookup or approved prompt replaces it.
/// A key that is not stored is only trusted by the user.
@MainActor
final class KnownHostsTrustTests: XCTestCase {
    /// Their own, so that no prompt of the app is answered or dropped.
    private var prompts: KnownHostsPromptCoordinator!
    private var knownHosts: KnownHostsStore!

    private let hostname = "host.example.com"
    private let failedLookup: Result<[SSHFPRecord], SSHFPResolverError> =
        .failure(.dnsStatus(hostname: "host.example.com", status: 2))

    override func setUp() async throws {
        try await super.setUp()
        keepLogLinesOutOfTheApp()
        let prompts = KnownHostsPromptCoordinator()
        self.prompts = prompts
        knownHosts = KnownHostsStore(promptCoordinator: prompts)
        addTeardownBlock { await prompts.resetForTesting() }
    }

    func testStoredKeyDecidesWhateverDNSSays() async throws {
        let cases: [(String, UInt8, Result<[SSHFPRecord], SSHFPResolverError>?, Bool)] = [
            ("matching DNS for a different key", 2, .success([sshfpRecord(2)]), false),
            ("failed lookup, same key", 1, failedLookup, true),
            ("failed lookup, different key", 2, failedLookup, false),
            ("different DNS record, same key", 1, .success([sshfpRecord(2)]), true),
        ]
        for (name, presented, dns, trusted) in cases {
            let container = try makeContainer()
            try store(fingerprint(1), in: container)
            let outcome = await check(fingerprint(presented), in: container, dns: dns)
            XCTAssertEqual(outcome, trusted ? .trusted : .keyMismatch, name)
            XCTAssertEqual(try storedFingerprints(in: container), [fingerprint(1)], name)
        }
    }

    func testApprovedPromptDoesNotReplaceAKeyStoredWhileItWasOpen() async throws {
        let container = try makeContainer()

        let outcome = await check(fingerprint(2), in: container) { _ in
            try self.store(self.fingerprint(1), in: container)
            return true
        }

        XCTAssertEqual(outcome, .keyMismatch)
        XCTAssertEqual(try storedFingerprints(in: container), [fingerprint(1)])
    }

    func testMatchingSSHFPRecordDoesNotTrustANewKeyWithoutTheUser() async throws {
        let container = try makeContainer()
        let dns: Result<[SSHFPRecord], SSHFPResolverError> = .success([sshfpRecord(1)])

        let declined = await check(fingerprint(1), in: container, dns: dns) { request in
            XCTAssertEqual(request.sshfpResult, .matches)
            return false
        }
        XCTAssertEqual(declined, .declined)
        XCTAssertEqual(try storedFingerprints(in: container), [])

        let approved = await check(fingerprint(1), in: container, dns: dns) { _ in true }
        XCTAssertEqual(approved, .trusted)
        XCTAssertEqual(try storedFingerprints(in: container), [fingerprint(1)])
    }

    func testPromptSaysWhyDNSCouldNotConfirmTheKey() async throws {
        let container = try makeContainer()
        let rsaRecord = SSHFPRecord(algorithm: 1, fingerprintType: 2, fingerprintHex: "aabb")
        let sha1Record = SSHFPRecord(algorithm: 4, fingerprintType: 1, fingerprintHex: "aabb")
        let failure = SSHFPResolverError.dnsStatus(hostname: hostname, status: 2)
        let cases: [(Result<[SSHFPRecord], SSHFPResolverError>?, SSHFPCheckResult?)] = [
            (nil, nil),
            (.success([]), .noRecord),
            (.success([rsaRecord, sha1Record]), .notComparable),
            (.failure(failure), .lookupFailed(reason: failure.localizedDescription)),
        ]
        for (dns, expected) in cases {
            let outcome = await check(fingerprint(1), in: container, dns: dns) { request in
                XCTAssertEqual(request.sshfpResult, expected)
                return false
            }
            XCTAssertEqual(outcome, .declined)
        }
    }

    func testOnlyAnotherFingerprintForTheSameAlgorithmIsAnSSHFPMismatch() async throws {
        let container = try makeContainer()

        let outcome = await check(fingerprint(1), in: container, dns: .success([sshfpRecord(2)]))

        XCTAssertEqual(outcome, .dnsMismatch)
    }

    func testChangedKeyBehindAJumpHostNamesTheRoute() async throws {
        let container = try makeContainer()
        try store(fingerprint(1), in: container)

        do {
            try await knownHosts.validate(
                KnownHostTrustRequest(
                    hostname: hostname,
                    port: 22,
                    fingerprint: fingerprint(2),
                    keyType: "ssh-rsa",
                    jumpHosts: ["jump.example.com"]
                ),
                container: container
            )
            XCTFail("Another key must stay a changed key")
        } catch let error as KnownHostsJumpRouteError {
            XCTAssertEqual(error.jumpHosts, ["jump.example.com"])
            guard case .keyMismatch = error.mismatch else {
                return XCTFail("Unexpected error: \(error.mismatch)")
            }
        }
        XCTAssertEqual(try storedFingerprints(in: container), [fingerprint(1)])

        let refused = await knownHosts.refusedKeyType(fingerprint: fingerprint(2), hostname: hostname, port: 22)
        XCTAssertEqual(refused, "ssh-rsa")
    }

    func testTrustedKeyTypeComesFromTheRecordThatDecides() async throws {
        let container = try makeContainer()
        let store: KnownHostsStore = knownHosts
        let unknownHost = await store.trustedKeyTypes(hostname: hostname, port: 22, container: container)
        XCTAssertEqual(unknownHost, [])

        let context = ModelContext(container)
        for (keyType, age) in [("ssh-rsa", 100.0), ("ssh-ed25519", 50.0)] {
            context.insert(KnownHostRecord(
                hostname: hostname,
                port: 22,
                keyFingerprint: "SHA256:\(keyType)",
                keyType: keyType,
                createdAt: Date(timeIntervalSinceNow: -age)
            ))
        }
        try context.save()

        let types = await store.trustedKeyTypes(hostname: hostname.uppercased(), port: 22, container: container)
        XCTAssertEqual(types, ["ssh-rsa"])
    }

    func testPromptBelongsToTheWindowThatShowsTheConnection() async throws {
        let container = try makeContainer()
        let coordinator: KnownHostsPromptCoordinator = prompts
        coordinator.registerScene("window-1")
        coordinator.registerScene("window-2")
        defer {
            coordinator.unregisterScene("window-1")
            coordinator.unregisterScene("window-2")
        }
        @MainActor final class CurrentWindow {
            var scene = "window-1"
        }
        let window = CurrentWindow()
        let attempt = coordinator.connectionAttemptStarted(
            to: [KnownHostEndpointKey(hostname: hostname, port: 22)],
            scene: { window.scene }
        )
        window.scene = "window-2"

        var scene: String?
        _ = await check(fingerprint(1), in: container) { _ in
            scene = coordinator.pendingRequest?.sceneID
            return false
        }
        XCTAssertEqual(scene, "window-2")

        coordinator.connectionAttemptEnded(attempt)
        _ = await check(fingerprint(1), in: container) { _ in
            scene = coordinator.pendingRequest?.sceneID
            return false
        }
        XCTAssertNotEqual(scene, "window-2")
    }

    /// The first line counts too when an editor has put a byte order mark in front of it.
    func testRevokedKeyInTheFirstLineOfAFileWithAByteOrderMarkIsNotImported() throws {
        let container = try makeContainer()
        // A whole ssh-ed25519 blob. Fifty-one arbitrary bytes are refused as a damaged key before revocation is read.
        let key = "ssh-ed25519 \(Self.ed25519Blob(7).base64EncodedString())"
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("known_hosts-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: url) }
        try (Data([0xEF, 0xBB, 0xBF]) + Data("@revoked * \(key)\n\(hostname) \(key)\n".utf8)).write(to: url)

        let summary = try KnownHostsImportExport.importKnownHosts(
            text: KnownHostsView.knownHostsText(at: url),
            context: ModelContext(container)
        )

        XCTAssertEqual(summary.revoked, ["\(hostname):22"])
        XCTAssertEqual(try storedFingerprints(in: container), [])
    }

    func testPinWithoutPaddingMatchesItsKeyAndIsStoredPadded() async throws {
        let container = try makeContainer()
        let unpadded = fingerprint(1).trimmingCharacters(in: CharacterSet(charactersIn: "="))
        XCTAssertNotEqual(unpadded, fingerprint(1))
        try store(unpadded, in: container)

        let otherKey = await check(fingerprint(2), in: container)
        XCTAssertEqual(otherKey, .keyMismatch)
        XCTAssertEqual(try storedFingerprints(in: container), [unpadded])

        let sameKey = await check(fingerprint(1), in: container)
        XCTAssertEqual(sameKey, .trusted)
        XCTAssertEqual(try storedFingerprints(in: container), [fingerprint(1)])
    }

    // MARK: - Helpers

    private enum Outcome: Equatable {
        case trusted
        case keyMismatch
        case dnsMismatch
        case declined
        case other(String)
    }

    /// Runs the connect-time check. `onPrompt` runs while the trust prompt is open and returns the
    /// user's answer; by default a prompt fails the test.
    private func check(
        _ fingerprint: String,
        in container: ModelContainer,
        dns: Result<[SSHFPRecord], SSHFPResolverError>? = nil,
        onPrompt: @escaping @MainActor (KnownHostTrustRequest) throws -> Bool = { _ in
            XCTFail("The check must not ask the user")
            return false
        }
    ) async -> Outcome {
        let answer = Task { @MainActor in
            while !Task.isCancelled {
                if let prompt = prompts.pendingRequest {
                    let approved = (try? onPrompt(prompt.trustRequest)) ?? false
                    prompts.respond(to: prompt, approved: approved)
                    return
                }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        defer { answer.cancel() }
        do {
            try await knownHosts.validate(
                KnownHostTrustRequest(hostname: hostname, port: 22, fingerprint: fingerprint, keyType: "ssh-ed25519"),
                container: container,
                sshfpPolicy: dns.map { SSHFPPolicy(resolver: StubSSHFPResolver(result: $0)) }
            )
            return .trusted
        } catch KnownHostsError.keyMismatch {
            return .keyMismatch
        } catch is SSHFPError {
            return .dnsMismatch
        } catch KnownHostsError.trustDenied {
            return .declined
        } catch {
            return .other(String(describing: error))
        }
    }

    private func makeContainer() throws -> ModelContainer {
        try ModelContainer(
            for: KnownHostRecord.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
    }

    private func store(_ fingerprint: String, in container: ModelContainer) throws {
        let context = ModelContext(container)
        context.insert(KnownHostRecord(hostname: hostname, port: 22, keyFingerprint: fingerprint, keyType: "ssh-ed25519"))
        try context.save()
    }

    private func storedFingerprints(in container: ModelContainer) throws -> [String] {
        try ModelContext(container).fetch(FetchDescriptor<KnownHostRecord>()).map(\.keyFingerprint)
    }

    private func fingerprint(_ byte: UInt8) -> String {
        "SHA256:\(Data(repeating: byte, count: 32).base64EncodedString())"
    }

    /// Public key blob: length-prefixed type, then a 32-byte key.
    private static func ed25519Blob(_ byte: UInt8) -> Data {
        var blob = Data()
        let type = Data("ssh-ed25519".utf8)
        var typeLength = UInt32(type.count).bigEndian
        blob.append(Data(bytes: &typeLength, count: 4))
        blob.append(type)
        let key = Data(repeating: byte, count: 32)
        var keyLength = UInt32(key.count).bigEndian
        blob.append(Data(bytes: &keyLength, count: 4))
        blob.append(key)
        return blob
    }

    private func sshfpRecord(_ byte: UInt8) -> SSHFPRecord {
        SSHFPRecord(
            algorithm: 4,
            fingerprintType: 2,
            fingerprintHex: String(repeating: String(format: "%02x", byte), count: 32)
        )
    }
}

private struct StubSSHFPResolver: SSHFPResolving {
    let result: Result<[SSHFPRecord], SSHFPResolverError>

    func records(hostname: String) async throws -> [SSHFPRecord] {
        try result.get()
    }
}
