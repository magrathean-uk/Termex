import Foundation
import SSHCore
import SwiftData
import XCTest
@testable import Termex

/// Passphrase changes, re-import and new keys keep the record and its secrets in step.
@MainActor
final class KeyRepairTests: XCTestCase {
    private struct SaveFailure: Error {}

    private let encryptedKey = Data(ThrowawayKeyFixtures.encryptedEd25519FixturePass.utf8)

    override func tearDown() async throws {
        KeyUnlockCache.shared.clear(id: "key-id")
        try await super.tearDown()
    }

    private func makeEncryptedRecord(in context: ModelContext, passphraseID: String? = nil) throws -> KeyRecord {
        let info = try OpenSSHPrivateKeyParser.publicKeyInfo(encryptedKey)
        let key = KeyRecord(
            name: "Deploy", keyType: info.type, keychainID: "key-id",
            passphraseKeychainID: passphraseID, publicKeyData: info.data
        )
        context.insert(key)
        try context.save()
        return key
    }

    func testPassphraseIsSavedOnlyWhenItUnlocksTheKey() throws {
        let context = try ArchiveImportFixture.makeContext()
        let store = ArchiveImportMemoryStore()
        store.seed("key-id", ThrowawayKeyFixtures.encryptedEd25519FixturePass)
        let key = try makeEncryptedRecord(in: context)

        XCTAssertThrowsError(try CredentialRepair.savePassphrase("wrong", for: key, secureStore: store.adapter)) {
            XCTAssertEqual($0 as? KeyRepairError, .wrongPassphrase)
        }
        XCTAssertNil(key.passphraseKeychainID)

        try CredentialRepair.savePassphrase("fixture-pass", for: key, secureStore: store.adapter)
        XCTAssertEqual(store.value(try XCTUnwrap(key.passphraseKeychainID)), "fixture-pass")
        XCTAssertFalse(context.hasChanges, "the record is saved with the secret")
    }

    func testImportChecksThePassphraseBeforeTheKeyIsSaved() async throws {
        let fixture = ThrowawayKeyFixtures.encryptedEd25519FixturePass
        do {
            try await KeyImportService.checkPassphrase("wrong", keyText: fixture)
            XCTFail("A wrong passphrase must be refused")
        } catch {
            XCTAssertEqual(error as? KeyRepairError, .wrongPassphrase)
        }
        try await KeyImportService.checkPassphrase("fixture-pass", keyText: "\n\(fixture)\n")
    }

    func testFailedSaveKeepsThePreviousPassphrase() throws {
        for previousID in ["phrase-id", nil] {
            let context = try ArchiveImportFixture.makeContext()
            let store = ArchiveImportMemoryStore()
            store.seed("key-id", ThrowawayKeyFixtures.encryptedEd25519FixturePass)
            store.seed("phrase-id", "before")
            let key = try makeEncryptedRecord(in: context, passphraseID: previousID)
            var writtenID: String?

            XCTAssertThrowsError(try CredentialRepair.savePassphrase(
                "fixture-pass", for: key, secureStore: store.adapter,
                save: { _ in
                    writtenID = key.passphraseKeychainID
                    throw SaveFailure()
                }
            ))

            XCTAssertEqual(key.passphraseKeychainID, previousID)
            XCTAssertEqual(store.value("phrase-id"), "before")
            if previousID == nil { XCTAssertNil(store.value(try XCTUnwrap(writtenID))) }
        }
    }

    func testReimportRefusesAnotherKeyAndRestoresTheSameOne() throws {
        let context = try ArchiveImportFixture.makeContext()
        let store = ArchiveImportMemoryStore()
        let key = try makeEncryptedRecord(in: context, passphraseID: "phrase-id")
        store.seed("phrase-id", "outdated")

        XCTAssertThrowsError(try CredentialRepair.reimportPrivateKey(
            KeyGenerator.generateEd25519(name: "other").privateKey, for: key, secureStore: store.adapter
        )) { XCTAssertEqual($0 as? KeyRepairError, .differentKey) }
        XCTAssertThrowsError(try CredentialRepair.reimportPrivateKey(encryptedKey, for: key, secureStore: store.adapter)) {
            XCTAssertEqual($0 as? KeyRepairError, .passphraseRequired)
        }
        XCTAssertThrowsError(try CredentialRepair.reimportPrivateKey(
            encryptedKey, for: key, passphrase: "fixture-pass", secureStore: store.adapter,
            save: { _ in throw SaveFailure() }
        ))
        XCTAssertNil(store.value("key-id"), "a failed save leaves no private key behind")
        XCTAssertEqual(store.value("phrase-id"), "outdated")

        // The saved passphrase is replaced even when the user does not ask to save one.
        try CredentialRepair.reimportPrivateKey(
            encryptedKey, for: key, passphrase: "fixture-pass", savesPassphrase: false, secureStore: store.adapter
        )
        XCTAssertEqual(store.value("key-id"), ThrowawayKeyFixtures.encryptedEd25519FixturePass)
        XCTAssertEqual(store.value("phrase-id"), "fixture-pass")
        XCTAssertEqual(key.passphraseKeychainID, "phrase-id")
    }

    func testFailedImportLeavesNoSecretAndNoRecord() throws {
        let context = try ArchiveImportFixture.makeContext()
        let saves = SaveRecorder()

        XCTAssertThrowsError(try KeyImportService.importKey(
            name: "New",
            keyText: ThrowawayKeyFixtures.encryptedEd25519FixturePass,
            passphrase: "fixture-pass",
            savePassphrase: true,
            secureStore: saves.adapter,
            modelContext: context,
            save: { _ in throw SaveFailure() }
        ))

        XCTAssertEqual(saves.savedIDs.count, 2)
        for id in saves.savedIDs { XCTAssertNil(saves.store.value(id)) }
        XCTAssertFalse(context.hasChanges)
        XCTAssertTrue(try context.fetch(FetchDescriptor<KeyRecord>()).isEmpty)
    }

    func testFailedRestoreOfAMissingKeyLeavesTheRecordAsItWas() throws {
        let context = try ArchiveImportFixture.makeContext()
        let store = ArchiveImportMemoryStore()
        let key = try makeEncryptedRecord(in: context)

        XCTAssertThrowsError(try KeyImportService.importKey(
            name: "Again",
            keyText: ThrowawayKeyFixtures.encryptedEd25519FixturePass,
            passphrase: "fixture-pass",
            savePassphrase: true,
            secureStore: store.adapter,
            modelContext: context,
            save: { _ in throw SaveFailure() }
        ))

        XCTAssertNil(store.value("key-id"))
        XCTAssertNil(key.passphraseKeychainID)
    }
}

/// Remembers which secrets were written, so a test can check that they are gone again.
private final class SaveRecorder: @unchecked Sendable {
    let store = ArchiveImportMemoryStore()
    private let lock = NSLock()
    private var ids: Set<String> = []

    var savedIDs: Set<String> { lock.withLock { ids } }

    var adapter: SecureStoreAdapter {
        var adapter = store.adapter
        let write = adapter.save
        adapter.save = { [self] id, data in
            _ = lock.withLock { ids.insert(id) }
            try write(id, data)
        }
        return adapter
    }
}

/// Unused secrets are only offered when it is certain which records exist.
@MainActor
final class UnusedSecretsTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName = ""

    override func setUp() async throws {
        try await super.setUp()
        suiteName = "UnusedSecretsTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suiteName)
        defaults = nil
        try await super.tearDown()
    }

    private func policy(sync: Bool, imports: CloudKitImportState = .unknown) -> DanglingReferencePolicy {
        DanglingReferencePolicy(
            syncEnabled: sync, ledger: DanglingReferenceLedger(defaults: defaults), importState: imports
        )
    }

    func testListsOnlySecretsThatNoRecordNames() throws {
        let context = try ArchiveImportFixture.makeContext()
        let password = UUID().uuidString
        let privateKey = UUID().uuidString
        let passphrase = UUID().uuidString
        let keyOnAnotherDevice = UUID().uuidString
        let orphan = UUID().uuidString
        let server = ServerProfile(name: "App", hostname: "app.example", username: "deploy", passwordKeychainID: password)
        server.preferredKeyIDs = [keyOnAnotherDevice]
        context.insert(server)
        context.insert(KeyRecord(name: "K", keyType: "ed25519", keychainID: privateKey, passphraseKeychainID: passphrase))
        try context.save()
        let store = ArchiveImportMemoryStore()
        let ids = [password, privateKey, passphrase, keyOnAnotherDevice, orphan, "termex.tailnet.apiToken"]
        ids.forEach { store.seed($0, "secret") }
        let items = ids.map { LocalSecureStore.StoredItem(id: $0) }

        let unused = try UnusedSecrets.find(in: context, policy: policy(sync: false), storedItems: { items })
        XCTAssertEqual(unused?.map(\.id), [orphan])

        // Asking for more than the unused one, as when a record arrives after the list was shown.
        try UnusedSecrets.delete(
            Set(ids), in: context, secureStore: store.adapter, policy: policy(sync: false), storedItems: { items }
        )
        XCTAssertEqual(store.deletedIDs, [orphan])
    }

    func testOffersNothingWhileRecordsMayStillBeInICloud() throws {
        let context = try ArchiveImportFixture.makeContext()
        let items = [LocalSecureStore.StoredItem(id: UUID().uuidString)]
        let store = ArchiveImportMemoryStore()

        XCTAssertNil(try UnusedSecrets.find(in: context, policy: policy(sync: true), storedItems: { items }))
        XCTAssertThrowsError(try UnusedSecrets.delete(
            Set(items.map(\.id)), in: context, secureStore: store.adapter, policy: policy(sync: true), storedItems: { items }
        ))
        XCTAssertTrue(store.deletedIDs.isEmpty)
        XCTAssertEqual(
            try UnusedSecrets.find(in: context, policy: policy(sync: true, imports: .settled), storedItems: { items })?.count, 1
        )

        // Sync was switched off before an import had finished.
        DanglingReferenceLedger(defaults: defaults).hasUnfinishedImport = true
        XCTAssertNil(try UnusedSecrets.find(in: context, policy: policy(sync: false), storedItems: { items }))
    }

    func testFindPropagatesLookupFailureAndAnEmptyRetrySucceeds() throws {
        struct FailedLookup: Error {}
        let context = try ArchiveImportFixture.makeContext()
        let local = policy(sync: false)

        XCTAssertThrowsError(try UnusedSecrets.find(
            in: context, policy: local, earlierRecordsPending: false,
            storedItems: { throw FailedLookup() }
        )) { error in
            XCTAssertTrue(error is FailedLookup)
        }
        XCTAssertEqual(try UnusedSecrets.find(
            in: context, policy: local, earlierRecordsPending: false, storedItems: { [] }
        ), [])
    }
}

@MainActor
final class WipeResultTests: XCTestCase {
    func testWipeReportsAndQueuesSecretsThatCouldNotBeDeleted() async throws {
        let suite = "WipeResultTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let context = try ArchiveImportFixture.makeContext()
        let kept = UUID().uuidString
        let removed = UUID().uuidString
        context.insert(ServerProfile(name: "A", hostname: "a.example", username: "u", passwordKeychainID: kept))
        context.insert(ServerProfile(name: "B", hostname: "b.example", username: "u", passwordKeychainID: removed))
        try context.save()

        var adapter = DefaultsAdapter.live
        adapter.setBool = { UserDefaults(suiteName: suite)?.set($0, forKey: $1) }
        adapter.setStringArray = { UserDefaults(suiteName: suite)?.set($0, forKey: $1) }
        adapter.removePersistentDomain = { _ in UserDefaults.standard.removePersistentDomain(forName: suite) }
        let policy = AppDataWipePolicy(
            secureStore: ArchiveImportMemoryStore().adapter,
            deleteAllSecureItems: {},
            defaults: adapter,
            bundleIdentifier: { suite },
            clearConfigBookmark: {},
            clearKeyUnlockCache: {},
            clearSessionStore: {},
            resetSettings: {},
            setAppLockEnabled: { _ in },
            setDemoModeEnabled: { _ in },
            stopTransfers: {},
            removeLocalFiles: { true },
            remainingSecureIDs: { [kept, "termex.tailnet.apiToken"] }
        )

        let result = try await policy.wipeAllAppData(in: context)

        XCTAssertFalse(result.removedAllSecrets)
        XCTAssertEqual(result.deletedSecureIDCount, 1)
        XCTAssertTrue(result.message.contains("could not be removed"))
        XCTAssertEqual(defaults.stringArray(forKey: AppDataMaintenance.pendingDeletedSecretsKey), [kept])
    }
}
