import Foundation
import SSHCore
import SwiftData
import XCTest
@testable import Termex

/// A store that cannot be read must not look like one without the record.
@MainActor
final class ConnectionStoreReadFailureTests: XCTestCase {
    private struct ReadFailure: Error {}

    /// The records of a real store, with the reads that a test wants to fail.
    private struct FailingSource: ConnectionRecordSource {
        let context: ModelContext
        var failing: Set<ConnectionStoreReadError.Records> = []

        func fetchConnectionKeys() throws -> [KeyRecord] {
            try check(.keys)
            return try context.fetchConnectionKeys()
        }

        func fetchConnectionCertificates() throws -> [CertificateRecord] {
            try check(.certificates)
            return try context.fetchConnectionCertificates()
        }

        func fetchConnectionServers() throws -> [ServerProfile] {
            try check(.servers)
            return try context.fetchConnectionServers()
        }

        func fetchConnectionServer(id: UUID) throws -> ServerProfile? {
            try check(.servers)
            return try context.fetchConnectionServer(id: id)
        }

        private func check(_ records: ConnectionStoreReadError.Records) throws {
            if failing.contains(records) { throw ReadFailure() }
        }
    }

    private final class SecretStore: @unchecked Sendable {
        var secrets: [String: Data] = [:]
        private(set) var readIDs: [String] = []

        var adapter: SecureStoreAdapter {
            SecureStoreAdapter(
                read: { [self] id in
                    readIDs.append(id)
                    return secrets[id]
                },
                presenceStatus: { [self] id in secrets[id] == nil ? .missing : .present },
                save: { [self] id, data in secrets[id] = data },
                delete: { [self] id in secrets[id] = nil }
            )
        }
    }

    private let store = SecretStore()

    private func makeContext() throws -> ModelContext {
        let schema = Schema([
            ServerProfile.self, KeyRecord.self, CertificateRecord.self,
            KnownHostRecord.self, Workplace.self, Snippet.self,
        ])
        return ModelContext(try ModelContainer(
            for: schema,
            configurations: [ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)]
        ))
    }

    private func addKeys(_ names: [String], to context: ModelContext) throws {
        for name in names {
            context.insert(KeyRecord(name: name, keyType: "ed25519", keychainID: "\(name)-id"))
            store.secrets["\(name)-id"] = KeyGenerator.generateEd25519(name: name).privateKey
        }
        try context.save()
    }

    private func resolve(
        _ server: ServerProfile,
        from source: any ConnectionRecordSource,
        agentForwarding: Bool = false
    ) async throws -> ConnectionPlan {
        try await ConnectionResolver.resolve(
            snapshot: ServerSnapshot(server: server),
            context: source,
            keyResolver: KeyMaterialResolver(secureStore: store.adapter) { _ in nil },
            secureStore: store.adapter,
            agentForwardingDefault: agentForwarding
        )
    }

    private func readFailure(
        _ server: ServerProfile,
        from source: any ConnectionRecordSource,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async throws -> ConnectionStoreReadError? {
        do {
            _ = try await resolve(server, from: source)
            XCTFail("A failed read must stop the connection.", file: file, line: line)
            return nil
        } catch let error as ConnectionStoreReadError {
            XCTAssertTrue(error.underlying is ReadFailure, file: file, line: line)
            return error
        }
    }

    private func keyServer(_ mode: AuthMode = .key) -> ServerProfile {
        ServerProfile(name: "keys", hostname: "keys.example", username: "deploy", authModeRaw: mode.rawValue)
    }

    func testFailedKeyReadIsNotReportedAsMissingKeys() async throws {
        let context = try makeContext()
        for records in [ConnectionStoreReadError.Records.keys, .certificates] {
            for mode in [AuthMode.key, .password, .auto] {
                let error = try await readFailure(
                    keyServer(mode), from: FailingSource(context: context, failing: [records])
                )
                XCTAssertEqual(error?.records, records)
            }
        }

        do {
            _ = try await resolve(keyServer(), from: FailingSource(context: context))
            XCTFail("An empty store has no key.")
        } catch AuthResolutionError.missingKeys {}
    }

    func testFailedCertificateReadDoesNotOfferTheKeyWithoutItsCertificate() async throws {
        let context = try makeContext()
        try addKeys(["alpha"], to: context)

        let error = try await readFailure(
            keyServer(), from: FailingSource(context: context, failing: [.certificates])
        )

        XCTAssertEqual(error?.records, .certificates)
    }

    func testReadableKeysAreOfferedByName() async throws {
        let context = try makeContext()
        try addKeys(["charlie", "alpha", "bravo"], to: context)

        let plan = try await resolve(keyServer(), from: FailingSource(context: context))

        guard case .keys(let materials) = plan.auth else { return XCTFail("Expected key authentication.") }
        XCTAssertEqual(materials.count, 3)
        XCTAssertEqual(store.readIDs.filter { $0.hasSuffix("-id") }, ["alpha-id", "bravo-id", "charlie-id"])
    }

    func testAutoGoesOnWithASavedPasswordAndSaysWhyNoKeyWasOffered() async throws {
        let context = try makeContext()
        let server = keyServer(.auto)
        server.passwordKeychainID = "password"
        store.secrets["password"] = Data("example".utf8)

        let plan = try await resolve(server, from: FailingSource(context: context, failing: [.keys]))

        guard case .password("example") = plan.auth else { return XCTFail("Expected the saved password.") }
        XCTAssertTrue(plan.report.authSummary.contains("Termex could not read its saved keys."), plan.report.authSummary)
    }

    func testAutoStillOffersAKeyFileOfTheConfigWhenStoredKeysCannotBeRead() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            ConfigStore.clearBookmark()
            try? FileManager.default.removeItem(at: folder)
        }
        let keyURL = folder.appendingPathComponent("deploy_key")
        try KeyGenerator.generateEd25519(name: "deploy").privateKey.write(to: keyURL)
        let configURL = folder.appendingPathComponent("config")
        try "Host keys.example\n  IdentityFile \(keyURL.path)\n".write(to: configURL, atomically: true, encoding: .utf8)
        try ConfigStore.saveBookmark(for: configURL)
        let context = try makeContext()
        let server = keyServer(.auto)
        server.passwordKeychainID = "password"
        store.secrets["password"] = Data("example".utf8)

        let plan = try await resolve(server, from: FailingSource(context: context, failing: [.keys]))

        guard case .keysThenPassword(let keys, "example") = plan.auth else {
            return XCTFail("Expected the key file and then the password.")
        }
        XCTAssertEqual(keys.count, 1)
        XCTAssertNotNil(keys.first?.privateKey)
    }

    func testFailedJumpHostReadIsNotReportedAsADeletedJumpHost() async throws {
        let context = try makeContext()
        let server = keyServer(.password)
        server.passwordKeychainID = "password"
        server.jumpHostID = UUID()
        store.secrets["password"] = Data("example".utf8)

        let error = try await readFailure(server, from: FailingSource(context: context, failing: [.servers]))
        XCTAssertEqual(error?.records, .servers)

        do {
            _ = try await resolve(server, from: FailingSource(context: context))
            XCTFail("The jump host is not in the store.")
        } catch AuthResolutionError.jumpHostNotFound {}
    }

    func testFailedReadsForAProxyJumpHostAreReported() async throws {
        let configURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer {
            ConfigStore.clearBookmark()
            try? FileManager.default.removeItem(at: configURL)
        }
        try """
        Host target.example
          ProxyJump bastion.example
        Host bastion.example
          IdentityFile ~/.ssh/bastion_key
        """.write(to: configURL, atomically: true, encoding: .utf8)
        try ConfigStore.saveBookmark(for: configURL)
        let context = try makeContext()
        let server = ServerProfile(name: "target", hostname: "target.example", username: "deploy", passwordKeychainID: "password")
        server.authModeRaw = AuthMode.password.rawValue
        store.secrets["password"] = Data("example".utf8)

        for records in [ConnectionStoreReadError.Records.servers, .keys, .certificates] {
            let error = try await readFailure(server, from: FailingSource(context: context, failing: [records]))
            XCTAssertEqual(error?.records, records)
        }

        try addKeys(["bastion_key"], to: context)
        let plan = try await resolve(server, from: FailingSource(context: context))
        XCTAssertEqual(plan.proxyHops.map(\.host.hostname), ["bastion.example"])
    }

    func testFailedReadForTheAgentIsInTheReport() async throws {
        let context = try makeContext()
        let server = keyServer(.password)
        server.passwordKeychainID = "password"
        store.secrets["password"] = Data("example".utf8)

        let plan = try await resolve(
            server, from: FailingSource(context: context, failing: [.keys]), agentForwarding: true
        )

        XCTAssertNil(plan.agentProvider)
        XCTAssertTrue(
            plan.report.authSummary.contains("Agent forwarding: no key. Termex could not read its saved keys."),
            plan.report.authSummary
        )
    }

    func testTheErrorScreenDoesNotAskForANewKeyOrJumpHost() {
        let error = ConnectionStoreReadError(records: .servers, underlying: ReadFailure())

        let diagnostic = SSHDiagnostic.from(error)

        XCTAssertEqual(diagnostic.title, "Saved Data Not Readable")
        XCTAssertEqual(diagnostic.summary, "Termex could not read its saved servers.")
        XCTAssertNil(diagnostic.autoFix)
        XCTAssertEqual(ServerConnectionTest.failedStep(for: error, reached: nil), .host)
        let keyError = ConnectionStoreReadError(records: .keys, underlying: ReadFailure())
        XCTAssertEqual(ServerConnectionTest.failedStep(for: keyError, reached: nil), .signIn)
    }
}
