import Foundation
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class ServerDuplicateTests: XCTestCase {
    private struct SaveFailure: Error {}

    func testCopyKeepsTheSettingsAndGetsItsOwnPassword() throws {
        let context = try makeContext()
        let secrets = SecretBox(["original": Data("secret".utf8)])
        let bastionID = UUID()
        let server = ServerProfile(
            name: "Web", hostname: "web.example.com", port: 2222, username: "deploy",
            passwordKeychainID: "original", authModeRaw: AuthMode.auto.rawValue,
            jumpHostID: bastionID, usePersistentTmux: true, startupCommand: "uptime",
            connectionTransportRaw: ConnectionTransport.removedMoshRawValue, keepAliveIntervalOverride: 30, agentForwardingOverride: true, isFavorite: true
        )
        context.insert(server)
        try context.save()

        let copy = try ServerDuplicate.save(
            of: server, among: [server], context: context, secureStore: secrets.adapter
        )

        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ServerProfile>()), 2)
        XCTAssertNotEqual(copy.id, server.id)
        XCTAssertEqual(copy.name, "Web Copy")
        XCTAssertEqual(copy.hostname, "web.example.com")
        XCTAssertEqual(copy.port, 2222)
        XCTAssertEqual(copy.username, "deploy")
        XCTAssertEqual(copy.authMode, .auto)
        XCTAssertEqual(copy.jumpHostID, bastionID)
        XCTAssertEqual(copy.connectionTransportRaw, ConnectionTransport.removedMoshRawValue)
        XCTAssertEqual(copy.connectionTransport, .ssh)
        XCTAssertEqual(server.connectionTransportRaw, ConnectionTransport.removedMoshRawValue)
        XCTAssertTrue(copy.usePersistentTmux)
        XCTAssertEqual(copy.startupCommand, "uptime")
        XCTAssertEqual(copy.keepAliveIntervalOverride, 30)
        XCTAssertEqual(copy.agentForwardingOverride, true)
        XCTAssertFalse(copy.isFavorite)

        let copiedID = try XCTUnwrap(copy.passwordKeychainID)
        XCTAssertNotEqual(copiedID, "original")
        secrets.adapter.delete("original")
        XCTAssertEqual(secrets.adapter.read(copiedID), Data("secret".utf8))
    }

    func testCopyOfAServerSavedWithMoshKeepsTheStoredValue() throws {
        let context = try makeContext()
        let server = ServerProfile(
            name: "Web", hostname: "web.example.com", username: "deploy",
            connectionTransportRaw: ConnectionTransport.removedMoshRawValue
        )
        context.insert(server)
        try context.save()

        let copy = try ServerDuplicate.save(
            of: server, among: [server], context: context, secureStore: SecretBox([:]).adapter
        )
        XCTAssertNil(copy.passwordKeychainID)
        XCTAssertEqual(copy.connectionTransportRaw, ConnectionTransport.removedMoshRawValue)
        XCTAssertEqual(copy.connectionTransport, .ssh)
        XCTAssertEqual(server.connectionTransportRaw, ConnectionTransport.removedMoshRawValue)
    }

    func testAFailedSaveLeavesNoCopyAndPreservesUnrelatedPendingEdits() throws {
        let context = try makeContext()
        let secrets = SecretBox(["original": Data("secret".utf8)])
        let server = ServerProfile(
            name: "Web", hostname: "web.example.com", username: "deploy", passwordKeychainID: "original"
        )
        let unrelated = ServerProfile(name: "Other", hostname: "other.example.com", username: "deploy")
        context.autosaveEnabled = false
        context.insert(server)
        context.insert(unrelated)
        try context.save()
        unrelated.name = "Pending name"

        XCTAssertThrowsError(try ServerDuplicate.save(
            of: server, among: [server, unrelated], context: context, secureStore: secrets.adapter,
            commit: { copyContext in
                XCTAssertFalse(copyContext === context)
                let draft = try XCTUnwrap(
                    copyContext.fetch(FetchDescriptor<ServerProfile>()).first { $0.name == "Web Copy" }
                )
                let copiedPasswordID = try XCTUnwrap(draft.passwordKeychainID)
                XCTAssertNotEqual(copiedPasswordID, "original")
                XCTAssertEqual(secrets.adapter.read(copiedPasswordID), Data("secret".utf8))
                throw SaveFailure()
            }
        )) { error in
            XCTAssertTrue(error is SaveFailure)
        }

        XCTAssertTrue(context.hasChanges)
        XCTAssertEqual(unrelated.name, "Pending name")
        let persistedContext = ModelContext(context.container)
        let persisted = try persistedContext.fetch(FetchDescriptor<ServerProfile>())
        XCTAssertEqual(Set(persisted.map(\.id)), [server.id, unrelated.id])
        XCTAssertEqual(persisted.first { $0.id == unrelated.id }?.name, "Other")
        XCTAssertEqual(secrets.ids, ["original"])
    }

    func testAPasswordThatCannotBeReadStopsTheCopyButAnAbsentOneDoesNot() throws {
        let context = try makeContext()
        let server = ServerProfile(
            name: "Web", hostname: "web.example.com", username: "deploy", passwordKeychainID: "original"
        )
        context.insert(server)
        try context.save()

        var locked = SecretBox([:]).adapter
        locked.presenceStatus = { _ in .unavailable(-25308) }
        XCTAssertThrowsError(try ServerDuplicate.save(
            of: server, among: [server], context: context, secureStore: locked
        ))
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ServerProfile>()), 1)

        let copy = try ServerDuplicate.save(
            of: server, among: [server], context: context, secureStore: SecretBox([:]).adapter
        )
        XCTAssertNil(copy.passwordKeychainID)
    }

    func testCopyNamesAreNumberedWhileTaken() {
        XCTAssertEqual(ServerDuplicate.copyName(for: "Web", taken: ["Web"]), "Web Copy")
        XCTAssertEqual(ServerDuplicate.copyName(for: "Web", taken: ["Web", "web copy"]), "Web Copy 2")
        XCTAssertEqual(ServerDuplicate.copyName(for: "Web", taken: ["Web Copy", "Web Copy 2"]), "Web Copy 3")
    }

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            ServerProfile.self, KeyRecord.self, CertificateRecord.self,
            KnownHostRecord.self, Workplace.self, Snippet.self,
        ])
        let container = try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        )
        return ModelContext(container)
    }
}

private final class SecretBox: @unchecked Sendable {
    private let lock = NSLock()
    private var secrets: [String: Data]

    init(_ secrets: [String: Data]) {
        self.secrets = secrets
    }

    var ids: Set<String> { lock.withLock { Set(secrets.keys) } }

    var adapter: SecureStoreAdapter {
        var adapter = SecureStoreAdapter.live
        adapter.read = { [self] id in lock.withLock { secrets[id] } }
        adapter.presenceStatus = { [self] id in lock.withLock { secrets[id] == nil ? .missing : .present } }
        adapter.save = { [self] id, data in lock.withLock { secrets[id] = data } }
        adapter.delete = { [self] id in lock.withLock { secrets[id] = nil } }
        adapter.migrateLegacyFiles = {}
        return adapter
    }
}
