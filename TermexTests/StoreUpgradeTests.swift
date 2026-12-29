import SwiftData
import XCTest
@testable import Termex

/// Opens stores in the shape that released versions left on devices.
final class StoreUpgradeTests: XCTestCase {
    private typealias Released = ReleasedStoreSchema
    private typealias Earlier = EarlierStoreSchema

    private let date = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: - The present two stores

    func testReleasedStoresOpenWithEveryFieldIntact() throws {
        let directory = try makeDirectory()
        let ids = (0..<8).map { _ in UUID() }
        let otherID = UUID()
        func data(_ text: String) -> Data { Data(text.utf8) }

        do {
            let context = ModelContext(try Released.makeContainer(in: directory))

            let server = Released.ServerProfile()
            server.id = ids[0]
            server.name = "Box"
            server.hostname = "box.example.com"
            server.port = 2222
            server.username = "deploy"
            server.passwordKeychainID = "password-id"
            server.authModeRaw = "auto"
            server.preferredKeyIDsData = data("keys")
            server.preferredCertificateIDsData = data("certificates")
            server.identitiesOnly = true
            server.portForwardsData = data("forwards")
            server.jumpHostID = otherID
            server.usePersistentTmux = true
            server.tmuxWorkingDirectory = "~/box"
            server.startupCommand = "uptime"
            server.startupSnippetIDsData = data("snippets")
            server.startupSnippetCommandsData = data("commands")
            server.environmentVariablesData = data("environment")
            server.connectionTransportRaw = "mosh"
            server.terminalTypeOverride = "xterm"
            server.textEncodingRaw = "isoLatin1"
            server.mouseReportingOverride = true
            server.optionAsMetaOverride = false
            server.deleteSendsBackspaceOverride = true
            server.forceLineModeOverride = false
            server.allowClipboardWritingOverride = true
            server.closeOnDisconnectOverride = false
            server.keepAliveIntervalOverride = 45
            server.sshfpCheckOverride = true
            server.agentForwardingOverride = false
            server.isFavorite = true
            context.insert(server)

            let key = Released.KeyRecord()
            key.id = ids[1]
            key.name = "Laptop"
            key.keyType = "ssh-ed25519"
            key.keychainID = "key-id"
            key.passphraseKeychainID = "passphrase-id"
            key.publicKeyData = data("public")
            key.fingerprint = "SHA256:key"
            key.comment = "a key"
            key.certificateIDsData = data("key certificates")
            context.insert(key)

            let certificate = Released.CertificateRecord()
            certificate.id = ids[2]
            certificate.name = "Certificate"
            certificate.certType = "user"
            certificate.publicKeyData = data("certificate")
            certificate.fingerprint = "SHA256:certificate"
            certificate.comment = "a certificate"
            certificate.principalsData = data("principals")
            certificate.validAfter = date
            certificate.validBefore = date.addingTimeInterval(60)
            certificate.signerKeyID = "signer"
            context.insert(certificate)

            let workplace = Released.Workplace()
            workplace.id = ids[3]
            workplace.name = "Office"
            workplace.serverIDsData = data("servers")
            context.insert(workplace)

            let snippet = Released.Snippet()
            snippet.id = ids[4]
            snippet.name = "List"
            snippet.command = "ls"
            snippet.createdAt = date
            snippet.sortOrderValue = 7
            snippet.insertModeRaw = "insert"
            snippet.sendModeRaw = "none"
            context.insert(snippet)

            let host = Released.KnownHostRecord()
            host.id = ids[5]
            host.hostname = "box.example.com"
            host.port = 2222
            host.keyFingerprint = "SHA256:host"
            host.keyType = "ssh-ed25519"
            host.publicKeyLine = "ssh-ed25519 AAAA"
            host.createdAt = date
            context.insert(host)

            let transfer = Released.TransferRecord()
            transfer.id = ids[6]
            transfer.serverID = ids[0].uuidString
            transfer.kind = .download
            transfer.localPath = "/tmp/one"
            transfer.remotePath = "/remote/one"
            transfer.bytesTotal = 100
            transfer.bytesTransferred = 40
            transfer.state = .failed
            transfer.failureReason = "timeout"
            transfer.sha256Local = "local"
            transfer.sha256Remote = "remote"
            transfer.createdAt = date
            transfer.finishedAt = date.addingTimeInterval(1)
            transfer.batchID = otherID
            transfer.batchSize = 3
            transfer.resumeOffset = 40
            transfer.temporaryPath = "/tmp/part"
            transfer.retryCount = 2
            transfer.lastErrorAt = date.addingTimeInterval(2)
            transfer.isResumable = true
            context.insert(transfer)

            let log = Released.SessionLogEntry(
                serverID: ids[0],
                hostname: "box.example.com",
                title: "Session",
                transcript: "output",
                comment: "note",
                isBookmarked: true,
                createdAt: date,
                updatedAt: date.addingTimeInterval(3)
            )
            log.id = ids[7]
            context.insert(log)

            try context.save()
        }

        let container = try TermexModelContainerFactory.makeContainer(syncMode: .localOnly, directory: directory)
        let context = ModelContext(container)

        let server = try only(ServerProfile.self, in: context)
        XCTAssertEqual(server.id, ids[0])
        XCTAssertEqual(server.name, "Box")
        XCTAssertEqual(server.hostname, "box.example.com")
        XCTAssertEqual(server.port, 2222)
        XCTAssertEqual(server.username, "deploy")
        XCTAssertEqual(server.passwordKeychainID, "password-id")
        XCTAssertEqual(server.authModeRaw, "auto")
        XCTAssertEqual(server.preferredKeyIDsData, data("keys"))
        XCTAssertEqual(server.preferredCertificateIDsData, data("certificates"))
        XCTAssertTrue(server.identitiesOnly)
        XCTAssertEqual(server.portForwardsData, data("forwards"))
        XCTAssertEqual(server.jumpHostID, otherID)
        XCTAssertTrue(server.usePersistentTmux)
        XCTAssertEqual(server.tmuxWorkingDirectory, "~/box")
        XCTAssertEqual(server.startupCommand, "uptime")
        XCTAssertEqual(server.startupSnippetIDsData, data("snippets"))
        XCTAssertEqual(server.startupSnippetCommandsData, data("commands"))
        XCTAssertEqual(server.environmentVariablesData, data("environment"))
        XCTAssertEqual(server.connectionTransportRaw, "mosh")
        XCTAssertEqual(server.connectionTransport, .ssh)
        XCTAssertEqual(server.terminalTypeOverride, "xterm")
        XCTAssertEqual(server.textEncodingRaw, "isoLatin1")
        XCTAssertEqual(server.mouseReportingOverride, true)
        XCTAssertEqual(server.optionAsMetaOverride, false)
        XCTAssertEqual(server.deleteSendsBackspaceOverride, true)
        XCTAssertEqual(server.forceLineModeOverride, false)
        XCTAssertEqual(server.allowClipboardWritingOverride, true)
        XCTAssertEqual(server.closeOnDisconnectOverride, false)
        XCTAssertEqual(server.keepAliveIntervalOverride, 45)
        XCTAssertEqual(server.sshfpCheckOverride, true)
        XCTAssertEqual(server.agentForwardingOverride, false)
        XCTAssertTrue(server.isFavorite)

        let key = try only(KeyRecord.self, in: context)
        XCTAssertEqual(key.id, ids[1])
        XCTAssertEqual(key.name, "Laptop")
        XCTAssertEqual(key.keyType, "ssh-ed25519")
        XCTAssertEqual(key.keychainID, "key-id")
        XCTAssertEqual(key.passphraseKeychainID, "passphrase-id")
        XCTAssertEqual(key.publicKeyData, data("public"))
        XCTAssertEqual(key.fingerprint, "SHA256:key")
        XCTAssertEqual(key.comment, "a key")
        XCTAssertEqual(key.certificateIDsData, data("key certificates"))

        let certificate = try only(CertificateRecord.self, in: context)
        XCTAssertEqual(certificate.id, ids[2])
        XCTAssertEqual(certificate.name, "Certificate")
        XCTAssertEqual(certificate.certType, "user")
        XCTAssertEqual(certificate.publicKeyData, data("certificate"))
        XCTAssertEqual(certificate.fingerprint, "SHA256:certificate")
        XCTAssertEqual(certificate.comment, "a certificate")
        XCTAssertEqual(certificate.principalsData, data("principals"))
        XCTAssertEqual(certificate.validAfter, date)
        XCTAssertEqual(certificate.validBefore, date.addingTimeInterval(60))
        XCTAssertEqual(certificate.signerKeyID, "signer")

        let workplace = try only(Workplace.self, in: context)
        XCTAssertEqual(workplace.id, ids[3])
        XCTAssertEqual(workplace.name, "Office")
        XCTAssertEqual(workplace.serverIDsData, data("servers"))

        let snippet = try only(Snippet.self, in: context)
        XCTAssertEqual(snippet.id, ids[4])
        XCTAssertEqual(snippet.name, "List")
        XCTAssertEqual(snippet.command, "ls")
        XCTAssertEqual(snippet.createdAt, date)
        XCTAssertEqual(snippet.sortOrderValue, 7)
        XCTAssertEqual(snippet.insertModeRaw, "insert")
        XCTAssertEqual(snippet.sendModeRaw, "none")

        let host = try only(KnownHostRecord.self, in: context)
        XCTAssertEqual(host.id, ids[5])
        XCTAssertEqual(host.hostname, "box.example.com")
        XCTAssertEqual(host.port, 2222)
        XCTAssertEqual(host.keyFingerprint, "SHA256:host")
        XCTAssertEqual(host.keyType, "ssh-ed25519")
        XCTAssertEqual(host.publicKeyLine, "ssh-ed25519 AAAA")
        XCTAssertEqual(host.createdAt, date)

        let transfer = try only(TransferRecord.self, in: context)
        XCTAssertEqual(transfer.id, ids[6])
        XCTAssertEqual(transfer.serverID, ids[0].uuidString)
        XCTAssertEqual(transfer.kind, .download)
        XCTAssertEqual(transfer.localPath, "/tmp/one")
        XCTAssertEqual(transfer.remotePath, "/remote/one")
        XCTAssertEqual(transfer.bytesTotal, 100)
        XCTAssertEqual(transfer.bytesTransferred, 40)
        XCTAssertEqual(transfer.state, .failed)
        XCTAssertEqual(transfer.failureReason, "timeout")
        XCTAssertEqual(transfer.sha256Local, "local")
        XCTAssertEqual(transfer.sha256Remote, "remote")
        XCTAssertEqual(transfer.createdAt, date)
        XCTAssertEqual(transfer.finishedAt, date.addingTimeInterval(1))
        XCTAssertEqual(transfer.batchID, otherID)
        XCTAssertEqual(transfer.batchSize, 3)
        XCTAssertEqual(transfer.resumeOffset, 40)
        XCTAssertEqual(transfer.temporaryPath, "/tmp/part")
        XCTAssertEqual(transfer.retryCount, 2)
        XCTAssertEqual(transfer.lastErrorAt, date.addingTimeInterval(2))
        XCTAssertTrue(transfer.isResumable)

        let log = try only(SessionLogEntry.self, in: context)
        XCTAssertEqual(log.id, ids[7])
        XCTAssertEqual(log.serverID, ids[0])
        XCTAssertEqual(log.hostname, "box.example.com")
        XCTAssertEqual(log.title, "Session")
        XCTAssertEqual(log.transcript, "output")
        XCTAssertEqual(log.comment, "note")
        XCTAssertTrue(log.isBookmarked)
        XCTAssertEqual(log.createdAt, date)
        XCTAssertEqual(log.updatedAt, date.addingTimeInterval(3))
    }

    // MARK: - Stores of earlier versions

    func testUpdateFromVersion2BringsEverythingAcrossOnce() throws {
        let directory = try makeDirectory()
        let serverID = UUID()
        try writeEarlierStore(named: "default.store", in: directory, serverID: serverID)

        do {
            let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
            let context = ModelContext(container)
            let server = try only(ServerProfile.self, in: context)
            XCTAssertEqual(server.id, serverID)
            XCTAssertEqual(server.hostname, "box.example.com")
            XCTAssertEqual(server.passwordKeychainID, "password-id")
            XCTAssertTrue(server.usePersistentTmux)
            let key = try only(KeyRecord.self, in: context)
            XCTAssertEqual(key.keychainID, "key-id")
            XCTAssertEqual(key.passphraseKeychainID, "passphrase-id")
            XCTAssertEqual(try only(CertificateRecord.self, in: context).name, "Certificate")
            XCTAssertEqual(try only(Workplace.self, in: context).name, "Office")
            XCTAssertEqual(try only(Snippet.self, in: context).command, "ls")
            XCTAssertEqual(try only(KnownHostRecord.self, in: context).keyFingerprint, "SHA256:host")

            context.delete(server)
            try context.save()
        }

        // A server that is deleted afterwards stays deleted, and nobody is asked about it.
        let reopened = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
        let context = ModelContext(reopened)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ServerProfile>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<KeyRecord>()), 1)
        XCTAssertNil(EarlierStoreTakeover(directory: directory).offer(in: reopened))

        // The old file is still there and still readable.
        let old = try makeEarlierContainer(named: "default.store", in: directory)
        XCTAssertEqual(try ModelContext(old).fetchCount(FetchDescriptor<Earlier.ServerProfile>()), 1)
    }

    func testStoresInUseAreOnlyFilledOnRequestAndNeverOverwritten() throws {
        let directory = try makeDirectory()
        let serverID = UUID()
        let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
        let context = ModelContext(container)
        context.insert(ServerProfile(id: serverID, name: "Newer", hostname: "new.example.com", username: "deploy"))
        context.insert(
            KnownHostRecord(hostname: "BOX.example.com", port: 22, keyFingerprint: "SHA256:newer", keyType: "ssh-ed25519")
        )
        try context.save()
        try writeEarlierStore(named: "default.store", in: directory, serverID: serverID)
        let earlier = EarlierStoreTakeover(directory: directory)

        XCTAssertFalse(try earlier.prepareToOpen())
        earlier.takeOverAtLaunch(into: container, isFirstOpen: false, syncMode: .localOnly)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<KeyRecord>()), 0)

        let offer = try XCTUnwrap(earlier.offer(in: container))
        XCTAssertEqual(offer, .init(keys: 1, certificates: 1, workplaces: 1, snippets: 1))

        try earlier.bringBack(into: container)
        let after = ModelContext(container)
        XCTAssertEqual(try only(ServerProfile.self, in: after).name, "Newer")
        XCTAssertEqual(try only(KnownHostRecord.self, in: after).keyFingerprint, "SHA256:newer")
        XCTAssertEqual(try only(KeyRecord.self, in: after).keychainID, "key-id")
        XCTAssertNil(earlier.offer(in: container))
    }

    func testLeavingTheEarlierDataOutEndsTheQuestion() throws {
        let directory = try makeDirectory()
        let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
        try writeEarlierStore(named: "default.store", in: directory, serverID: UUID())
        let earlier = EarlierStoreTakeover(directory: directory)
        XCTAssertNotNil(earlier.offer(in: container))

        earlier.leaveOut()

        XCTAssertNil(earlier.offer(in: container))
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<ServerProfile>()), 0)
    }

    func testOnlyAFolderWithoutAPresentStoreIsAFirstOpen() throws {
        for (stores, isFirst) in [
            ([], true), (["default.store"], true),
            (["LocalData.store"], false), (["default.store", "LocalData.store"], false),
            (["SyncedData.store", "LocalData.store"], false), (["SyncedData.store"], false),
        ] {
            let directory = try makeDirectory()
            for name in stores {
                try Data().write(to: directory.appendingPathComponent(name))
            }
            XCTAssertEqual(try EarlierStoreTakeover(directory: directory).prepareToOpen(), isFirst, "\(stores)")
        }
    }

    /// A partial restore can bring the local store back without the synced one. Records that were deleted on purpose
    /// must not return without a question.
    func testALocalStoreAloneIsNoFirstLaunch() throws {
        for bringsBack in [true, false] {
            let directory = try makeDirectory()
            do {
                _ = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
            }
            for name in ["SyncedData.store", "SyncedData.store-wal", "SyncedData.store-shm"] {
                try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
            try writeEarlierStore(named: "default.store", in: directory, serverID: UUID())
            let earlier = EarlierStoreTakeover(directory: directory)

            // Every launch asks until there is an answer.
            for _ in 0..<2 {
                let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
                XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Snippet>()), 0)
                XCTAssertTrue(earlier.hasPendingDefaultStore)
                XCTAssertEqual(try XCTUnwrap(earlier.offer(in: container)).snippets, 1)
            }
            do {
                let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
                if bringsBack { try earlier.bringBack(into: container) } else { earlier.leaveOut() }
            }
            for _ in 0..<2 {
                let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
                XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<Snippet>()), bringsBack ? 1 : 0)
                XCTAssertNil(earlier.offer(in: container))
            }

            let old = try makeEarlierContainer(named: "default.store", in: directory)
            XCTAssertEqual(try ModelContext(old).fetchCount(FetchDescriptor<Earlier.Snippet>()), 1)
        }
    }

    func testFirstLaunchWithICloudTakesOnlyTheTrustedHostsAndAsksForTheRest() throws {
        let directory = try makeDirectory()
        try writeEarlierStore(named: "default.store", in: directory, serverID: UUID())
        let earlier = EarlierStoreTakeover(directory: directory)
        XCTAssertTrue(try earlier.prepareToOpen())
        // The records decide, so the container needs no iCloud account.
        let container = try TermexModelContainerFactory.makeContainer(syncMode: .localOnly, directory: directory)
        earlier.takeOverAtLaunch(into: container, isFirstOpen: true, syncMode: .appleCloud)

        let context = ModelContext(container)
        XCTAssertEqual(try only(KnownHostRecord.self, in: context).keyFingerprint, "SHA256:host")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Snippet>()), 0)
        XCTAssertEqual(
            earlier.offer(in: container), .init(servers: 1, keys: 1, certificates: 1, workplaces: 1, snippets: 1)
        )
    }

    func testTrustedHostsOfVersion3MoveToTheLocalStore() throws {
        let directory = try makeDirectory()
        let serverID = UUID()
        // 3.0.0 kept them in the synced store and had no local one.
        try writeEarlierStore(named: "SyncedData.store", in: directory, serverID: serverID)

        let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)

        let context = ModelContext(container)
        XCTAssertEqual(try only(ServerProfile.self, in: context).id, serverID)
        XCTAssertEqual(try only(KeyRecord.self, in: context).keychainID, "key-id")
        XCTAssertEqual(try only(KnownHostRecord.self, in: context).keyFingerprint, "SHA256:host")
    }

    /// The only copy of the trusted hosts must not be opened, and so lose them, before they are set aside.
    func testStoreOfVersion3StaysUntouchedUntilItsCopyIsComplete() throws {
        let store = "SyncedData.store"
        for failure in [store, "\(store)-wal", "incoming"] {
            let directory = try makeDirectory()
            // Bytes of its own instead of a store: nothing may open them.
            for name in [store, "\(store)-wal"] {
                try Data(name.utf8).write(to: directory.appendingPathComponent(name))
            }
            var earlier = EarlierStoreTakeover(directory: directory)
            earlier.files = FailingFiles(failingFor: failure)
            let setAside = directory.appendingPathComponent("TermexEarlierStore/SyncedData", isDirectory: true)

            XCTAssertThrowsError(try earlier.prepareToOpen(), failure) { error in
                guard case EarlierStoreTakeover.TakeoverError.notSetAside = error else {
                    return XCTFail("\(failure): \(error)")
                }
                XCTAssertTrue(error.localizedDescription.contains("try again"), error.localizedDescription)
            }
            XCTAssertFalse(FileManager.default.fileExists(atPath: setAside.path), failure)

            // The next try makes the whole copy, whatever the first one left.
            earlier.files = .default
            XCTAssertFalse(try earlier.prepareToOpen())
            for name in [store, "\(store)-wal"] {
                XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent(name)), Data(name.utf8), failure)
                XCTAssertEqual(try Data(contentsOf: setAside.appendingPathComponent(name)), Data(name.utf8), failure)
            }
        }
    }

    func testFailedCopyOfVersion3StopsTheLaunchAndARetryBringsTheTrustedHostsOnce() throws {
        let directory = try makeDirectory()
        let serverID = UUID()
        try writeEarlierStore(named: "SyncedData.store", in: directory, serverID: serverID)
        // A file where the folder for the copy has to be.
        let blocker = directory.appendingPathComponent("TermexEarlierStore")
        try Data().write(to: blocker)

        for _ in 0..<3 {
            XCTAssertThrowsError(try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory))
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: directory.appendingPathComponent("LocalData.store").path)
            )
        }

        try FileManager.default.removeItem(at: blocker)
        do {
            let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
            let context = ModelContext(container)
            XCTAssertEqual(try only(ServerProfile.self, in: context).id, serverID)
            XCTAssertEqual(try only(KnownHostRecord.self, in: context).keyFingerprint, "SHA256:host")
            context.insert(
                KnownHostRecord(
                    hostname: "new.example.com", port: 22, keyFingerprint: "SHA256:newer", keyType: "ssh-ed25519"
                )
            )
            try context.save()
        }

        let reopened = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
        let hosts = try ModelContext(reopened).fetch(FetchDescriptor<KnownHostRecord>())
        XCTAssertEqual(hosts.map(\.keyFingerprint).sorted(), ["SHA256:host", "SHA256:newer"])
    }

    /// The copy of the old store can outlive its import. It must not bring back what the user deletes later.
    func testDeletedTrustedHostStaysDeletedWhenTheOldCopyCannotBeRemoved() throws {
        let directory = try makeDirectory()
        try writeEarlierStore(named: "SyncedData.store", in: directory, serverID: UUID())
        let copy = directory.appendingPathComponent("TermexEarlierStore/SyncedData/SyncedData.store")
        var earlier = EarlierStoreTakeover(directory: directory)
        earlier.files = FailingFiles(failingFor: "SyncedData")

        for launch in 1...3 {
            let isFirstOpen = try earlier.prepareToOpen()
            let container = try TermexModelContainerFactory.makeContainer(syncMode: .localOnly, directory: directory)
            earlier.takeOverAtLaunch(into: container, isFirstOpen: isFirstOpen, syncMode: .localOnly)

            let context = ModelContext(container)
            let hosts = try context.fetch(FetchDescriptor<KnownHostRecord>())
            XCTAssertEqual(hosts.map(\.keyFingerprint), launch == 1 ? ["SHA256:host"] : [], "launch \(launch)")
            XCTAssertTrue(FileManager.default.fileExists(atPath: copy.path))
            for host in hosts { context.delete(host) }
            try context.save()
        }

        // The cleanup is tried again at every launch, and only the cleanup.
        let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<KnownHostRecord>()), 0)
        let left = try FileManager.default.contentsOfDirectory(atPath: directory.appendingPathComponent("TermexEarlierStore").path)
        XCTAssertEqual(left, [])
    }

    func testTrustedHostsAreTriedAgainWhenTheyWereNotSaved() throws {
        let directory = try makeDirectory()
        try writeEarlierStore(named: "SyncedData.store", in: directory, serverID: UUID())
        let earlier = EarlierStoreTakeover(directory: directory)
        let isFirstOpen = try earlier.prepareToOpen()
        let container = try TermexModelContainerFactory.makeContainer(syncMode: .localOnly, directory: directory)
        // The copy cannot be read at the first try.
        let copy = directory.appendingPathComponent("TermexEarlierStore/SyncedData/SyncedData.store")
        let readable = try Data(contentsOf: copy)
        let log = URL(fileURLWithPath: copy.path + "-wal")
        let readableLog = try? Data(contentsOf: log)
        try Data(repeating: 0x5A, count: 8192).write(to: copy)
        try? FileManager.default.removeItem(at: log)
        earlier.takeOverAtLaunch(into: container, isFirstOpen: isFirstOpen, syncMode: .localOnly)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<KnownHostRecord>()), 0)

        try readable.write(to: copy)
        try readableLog?.write(to: log)
        earlier.takeOverAtLaunch(into: container, isFirstOpen: false, syncMode: .localOnly)

        XCTAssertEqual(try only(KnownHostRecord.self, in: ModelContext(container)).keyFingerprint, "SHA256:host")
        XCTAssertFalse(FileManager.default.fileExists(atPath: copy.path))
    }

    func testDamagedEarlierStoreLeavesTheAppUsableAndIsNotTriedForEver() throws {
        let directory = try makeDirectory()
        let store = directory.appendingPathComponent("default.store")
        let damaged = Data(repeating: 0x5A, count: 8192)
        try damaged.write(to: store)

        let container = try TermexModelContainerFactory.openStores(syncMode: .localOnly, directory: directory)
        XCTAssertEqual(try ModelContext(container).fetchCount(FetchDescriptor<ServerProfile>()), 0)
        XCTAssertEqual(try Data(contentsOf: store), damaged)

        let earlier = EarlierStoreTakeover(directory: directory)
        XCTAssertThrowsError(try earlier.bringBack(into: container)) { error in
            XCTAssertFalse(error is EarlierStoreTakeover.TakeoverError)
        }
        XCTAssertThrowsError(try earlier.bringBack(into: container)) { error in
            XCTAssertTrue(error is EarlierStoreTakeover.TakeoverError)
        }
    }

    func testOfferMessageCountsWhatIsMissing() {
        let message = StartupRecoveryContent.earlierDataMessage(
            .init(servers: 2, keys: 1, trustedHosts: 3),
            mayStillSync: false
        )
        XCTAssertTrue(message.contains("2 servers, 1 key and 3 trusted hosts"), message)
        XCTAssertFalse(message.contains("iCloud"), message)
    }

    // MARK: - Helpers

    private func makeDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("termex-upgrade-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func only<Record: PersistentModel>(
        _ type: Record.Type,
        in context: ModelContext,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> Record {
        let records = try context.fetch(FetchDescriptor<Record>())
        XCTAssertEqual(records.count, 1, file: file, line: line)
        return try XCTUnwrap(records.first, file: file, line: line)
    }

    private func makeEarlierContainer(named name: String, in directory: URL) throws -> ModelContainer {
        try ModelContainer(
            for: Earlier.schema,
            configurations: [
                ModelConfiguration(
                    schema: Earlier.schema,
                    url: directory.appendingPathComponent(name),
                    cloudKitDatabase: .none
                ),
            ]
        )
    }

    /// One record of each kind, written with the frozen models.
    private func writeEarlierStore(named name: String, in directory: URL, serverID: UUID) throws {
        let context = ModelContext(try makeEarlierContainer(named: name, in: directory))
        let server = Earlier.ServerProfile(
            id: serverID,
            name: "Box",
            hostname: "box.example.com",
            port: 22,
            username: "deploy",
            authModeRaw: "key"
        )
        server.passwordKeychainID = "password-id"
        server.usePersistentTmux = true
        context.insert(server)
        let key = Earlier.KeyRecord(id: UUID(), name: "Laptop", keyType: "ssh-ed25519", keychainID: "key-id")
        key.passphraseKeychainID = "passphrase-id"
        context.insert(key)
        context.insert(
            Earlier.CertificateRecord(id: UUID(), name: "Certificate", certType: "user", publicKeyData: Data("c".utf8))
        )
        context.insert(
            Earlier.Workplace(id: UUID(), name: "Office", serverIDsData: try JSONEncoder().encode([serverID]))
        )
        context.insert(Earlier.Snippet(id: UUID(), name: "List", command: "ls", createdAt: date))
        context.insert(
            Earlier.KnownHostRecord(
                id: UUID(),
                hostname: "box.example.com",
                port: 22,
                keyFingerprint: "SHA256:host",
                keyType: "ssh-ed25519",
                createdAt: date
            )
        )
        try context.save()
    }
}

/// Throws when a file operation targets the named file or folder.
private final class FailingFiles: FileManager, @unchecked Sendable {
    private let name: String

    init(failingFor name: String) {
        self.name = name
        super.init()
    }

    override func copyItem(at source: URL, to destination: URL) throws {
        try check(source)
        try super.copyItem(at: source, to: destination)
    }

    override func moveItem(at source: URL, to destination: URL) throws {
        try check(source)
        try super.moveItem(at: source, to: destination)
    }

    override func removeItem(at url: URL) throws {
        try check(url)
        try super.removeItem(at: url)
    }

    private func check(_ source: URL) throws {
        if source.lastPathComponent == name { throw CocoaError(.fileWriteOutOfSpace) }
    }
}
