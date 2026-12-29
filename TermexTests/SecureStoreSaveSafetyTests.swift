import Foundation
import Security
import XCTest
@testable import Termex

/// Issue #24: a failed save must never cost the user the previous secret.
final class SecureStoreSaveSafetyTests: XCTestCase {
    /// In-memory Keychain double with injectable failures.
    private final class FakeKeychain: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Data?
        var failUpdateWith: OSStatus?
        var failAddWith: OSStatus?
        /// Runs just before `add`, outside the lock, to simulate another writer racing us.
        var beforeAdd: (() -> Void)?
        private(set) var addCalls = 0

        init(existing: Data?) { value = existing }

        var stored: Data? {
            get { lock.withLock { value } }
            set { lock.withLock { value = newValue } }
        }

        var operations: LocalSecureStore.KeychainOperations {
            .init(
                add: { [self] attributes in
                    beforeAdd?()
                    return lock.withLock {
                        addCalls += 1
                        if let failAddWith { return failAddWith }
                        if value != nil { return errSecDuplicateItem }
                        value = (attributes as NSDictionary)[kSecValueData as String] as? Data
                        return errSecSuccess
                    }
                },
                update: { [self] _, attributes in
                    lock.withLock {
                        if let failUpdateWith { return failUpdateWith }
                        guard value != nil else { return errSecItemNotFound }
                        value = (attributes as NSDictionary)[kSecValueData as String] as? Data
                        return errSecSuccess
                    }
                }
            )
        }
    }

    private let old = Data("old-secret".utf8)
    private let new = Data("new-secret".utf8)

    func testStagingAnUnreadableCredentialPerformsNoWritesOrDeletes() {
        let statuses: [LocalSecureStore.SecretPresenceStatus] = [
            .present, .unavailable(errSecInteractionNotAllowed), .unavailable(errSecAuthFailed)
        ]
        for status in statuses {
            var staged = StagedSecrets(SecureStoreAdapter(
                read: { _ in nil },
                presenceStatus: { _ in status },
                save: { _, _ in XCTFail("An unreadable credential must never be replaced") },
                delete: { _ in XCTFail("An unreadable credential must never be deleted") }
            ))
            XCTAssertThrowsError(try staged.save("synthetic", new))
            staged.rollback()
        }
    }

    func testStagingRollsBackReadableAndNewCredentialsAfterRepeatedWrites() throws {
        for previous in [old, nil] {
            let keychain = FakeKeychain(existing: previous)
            var staged = StagedSecrets(SecureStoreAdapter(
                read: { _ in keychain.stored },
                presenceStatus: { _ in keychain.stored == nil ? .missing : .present },
                save: { _, value in keychain.stored = value },
                delete: { _ in keychain.stored = nil }
            ))
            try staged.save("synthetic", new)
            XCTAssertEqual(keychain.stored, new)
            try staged.save("synthetic", Data())
            XCTAssertEqual(keychain.stored, Data())
            staged.rollback()
            XCTAssertEqual(keychain.stored, previous)
        }
    }

    private func assertSaveFails(
        _ keychain: FakeKeychain,
        with expected: OSStatus,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertThrowsError(try LocalSecureStore.save(id: "a", data: new, keychain: keychain.operations), file: file, line: line) { error in
            guard case LocalSecureStore.LocalStoreError.saveFailed(let status) = error else {
                return XCTFail("Unexpected error \(error)", file: file, line: line)
            }
            XCTAssertEqual(status, expected, file: file, line: line)
        }
    }

    /// The old secret is still stored but the update cannot see it (another writer, or a
    /// Keychain that reports it missing), so save falls through to add, and add fails.
    func testFailedAddKeepsPreviousSecret() {
        let keychain = FakeKeychain(existing: old)
        keychain.failUpdateWith = errSecItemNotFound
        keychain.failAddWith = errSecInteractionNotAllowed

        assertSaveFails(keychain, with: errSecInteractionNotAllowed)

        XCTAssertEqual(keychain.addCalls, 1, "the failing add was not exercised")
        XCTAssertEqual(keychain.stored, old)
    }

    func testFailedUpdateKeepsPreviousSecretAndDoesNotAdd() {
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecParam] {
            let keychain = FakeKeychain(existing: old)
            keychain.failUpdateWith = status

            assertSaveFails(keychain, with: status)

            XCTAssertEqual(keychain.stored, old)
            XCTAssertEqual(keychain.addCalls, 0, "a non-missing update error must not fall through to add")
        }
    }

    func testFailedAddWithNothingStoredThrows() {
        let keychain = FakeKeychain(existing: nil)
        keychain.failAddWith = errSecInteractionNotAllowed

        assertSaveFails(keychain, with: errSecInteractionNotAllowed)

        XCTAssertEqual(keychain.addCalls, 1)
        XCTAssertNil(keychain.stored)
    }

    func testSaveReplacesExistingSecret() throws {
        let keychain = FakeKeychain(existing: old)

        try LocalSecureStore.save(id: "a", data: new, keychain: keychain.operations)

        XCTAssertEqual(keychain.stored, new)
        XCTAssertEqual(keychain.addCalls, 0)
    }

    func testSaveAddsWhenNothingExists() throws {
        let keychain = FakeKeychain(existing: nil)

        try LocalSecureStore.save(id: "a", data: new, keychain: keychain.operations)

        XCTAssertEqual(keychain.stored, new)
    }

    func testConcurrentAddOfSameIDEndsWithOurValue() throws {
        let keychain = FakeKeychain(existing: nil)
        keychain.beforeAdd = { keychain.stored = Data("other-writer".utf8) }

        try LocalSecureStore.save(id: "a", data: new, keychain: keychain.operations)

        XCTAssertEqual(keychain.stored, new)
    }

    func testRealKeychainSaveTwiceReadsLatest() throws {
        let id = UUID().uuidString
        defer { LocalSecureStore.delete(id: id) }

        try LocalSecureStore.save(id: id, data: old)
        XCTAssertEqual(LocalSecureStore.read(id: id), old)
        try LocalSecureStore.save(id: id, data: new)

        XCTAssertEqual(LocalSecureStore.read(id: id), new)
    }
}
