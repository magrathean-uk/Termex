import Foundation
import SwiftData
import XCTest
@testable import Termex

/// A stored host key decides at connect: no DNS record, failed lookup or approved prompt replaces it.
@MainActor
final class KnownHostsTrustTests: XCTestCase {
    private let hostname = "host.example.com"
    private let failedLookup: Result<[SSHFPRecord], SSHFPResolverError> =
        .failure(.dnsStatus(hostname: "host.example.com", status: 2))

    override func setUp() async throws {
        try await super.setUp()
        KnownHostsPromptCoordinator.shared.resetForTesting()
    }

    func testMatchingSSHFPRecordDoesNotReplaceAnotherTrustedKey() async throws {
        let container = try makeContainer()
        try store(fingerprint(1), in: container)

        let outcome = await check(fingerprint(2), in: container, dns: .success([sshfpRecord(2)]))

        XCTAssertEqual(outcome, .keyMismatch)
        XCTAssertEqual(try storedFingerprints(in: container), [fingerprint(1)])
    }

    func testApprovedPromptDoesNotReplaceAKeyStoredWhileItWasOpen() async throws {
        let container = try makeContainer()

        let outcome = await check(fingerprint(2), in: container) {
            try self.store(self.fingerprint(1), in: container)
            return true
        }

        XCTAssertEqual(outcome, .keyMismatch)
        XCTAssertEqual(try storedFingerprints(in: container), [fingerprint(1)])
    }

    func testFailedSSHFPLookupLeavesAKnownHostToItsStoredKey() async throws {
        let container = try makeContainer()
        try store(fingerprint(1), in: container)

        let sameKey = await check(fingerprint(1), in: container, dns: failedLookup)
        let otherKey = await check(fingerprint(2), in: container, dns: failedLookup)

        XCTAssertEqual(sameKey, .trusted)
        XCTAssertEqual(otherKey, .keyMismatch)
        XCTAssertEqual(try storedFingerprints(in: container), [fingerprint(1)])
    }

    func testFailedSSHFPLookupDoesNotOfferANewHostForTrust() async throws {
        let container = try makeContainer()

        let outcome = await check(fingerprint(1), in: container, dns: failedLookup)

        XCTAssertEqual(outcome, .lookupFailed)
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
        case lookupFailed
        case other(String)
    }

    /// Runs the connect-time check. `onPrompt` runs while the trust prompt is open and returns the
    /// user's answer; by default a prompt fails the test.
    private func check(
        _ fingerprint: String,
        in container: ModelContainer,
        dns: Result<[SSHFPRecord], SSHFPResolverError>? = nil,
        onPrompt: @escaping @MainActor () throws -> Bool = {
            XCTFail("The check must not ask the user")
            return false
        }
    ) async -> Outcome {
        let answer = Task { @MainActor in
            while !Task.isCancelled {
                if let prompt = KnownHostsPromptCoordinator.shared.pendingRequest {
                    let approved = (try? onPrompt()) ?? false
                    KnownHostsPromptCoordinator.shared.respond(to: prompt, approved: approved)
                    return
                }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        defer { answer.cancel() }
        do {
            try await KnownHostsStore.shared.validate(
                KnownHostTrustRequest(hostname: hostname, port: 22, fingerprint: fingerprint, keyType: "ssh-ed25519"),
                container: container,
                sshfpPolicy: dns.map { SSHFPPolicy(resolver: StubSSHFPResolver(result: $0)) }
            )
            return .trusted
        } catch KnownHostsError.keyMismatch {
            return .keyMismatch
        } catch is SSHFPResolverError {
            return .lookupFailed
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
