import SSHCore
import SwiftData
import XCTest
@testable import Termex

@MainActor
final class ServerConnectionTestTests: XCTestCase {
    private actor LoginRecorder {
        private(set) var logins: [(host: SSHHost, authentication: SSHAuthentication, hops: [SSHProxyHop])] = []

        func record(_ host: SSHHost, _ authentication: SSHAuthentication, _ hops: [SSHProxyHop]) {
            logins.append((host, authentication, hops))
        }
    }

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([
            ServerProfile.self, KeyRecord.self, CertificateRecord.self,
            KnownHostRecord.self, Workplace.self, Snippet.self,
        ])
        return try ModelContainer(for: schema, configurations: [
            ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        ])
    }

    private func draft(password: String, jump: OnboardingJumpHostDraft? = nil) -> OnboardingServerDraft {
        OnboardingServerDraft(
            name: "Prod",
            hostname: "prod.example.com",
            port: 2200,
            username: "deploy",
            password: password,
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: nil,
            customJumpHost: jump
        )
    }

    private func password(_ authentication: SSHAuthentication?) -> String? {
        guard case let .password(password) = authentication else { return nil }
        return password
    }

    func testTypedLoginsAreTriedAsTypedAndNothingIsSaved() async throws {
        let container = try makeContainer()
        let recorder = LoginRecorder()
        let jump = OnboardingJumpHostDraft(
            name: "",
            hostname: "jump.example.com",
            port: 22,
            username: "ops",
            password: "jump-secret",
            authMode: .password,
            preferredKeyIDs: [],
            preferredCertificateIDs: [],
            identitiesOnly: false
        )

        let host = try await ServerConnectionTest.run(
            draft: draft(password: "typed ", jump: jump),
            savedPasswordID: "saved",
            container: container,
            secureStore: storeWithSavedPassword,
            login: { host, authentication, hops, _, _, _ in await recorder.record(host, authentication, hops) },
            requestPassphrase: { _ in nil }
        )

        let logins = await recorder.logins
        let login = try XCTUnwrap(logins.first)
        XCTAssertEqual(host.hostname, "prod.example.com")
        XCTAssertEqual(login.host.port, 2200)
        XCTAssertEqual(password(login.authentication), "typed ")
        XCTAssertEqual(login.hops.map(\.host.hostname), ["jump.example.com"])
        XCTAssertEqual(password(login.hops.first?.authentication), "jump-secret")
        XCTAssertTrue(try ModelContext(container).fetch(FetchDescriptor<ServerProfile>()).isEmpty)
    }

    func testSavedPasswordIsUsedWhileTheFieldIsEmpty() async throws {
        let recorder = LoginRecorder()
        _ = try await ServerConnectionTest.run(
            draft: draft(password: ""),
            savedPasswordID: "saved",
            container: try makeContainer(),
            secureStore: storeWithSavedPassword,
            login: { host, authentication, hops, _, _, _ in await recorder.record(host, authentication, hops) },
            requestPassphrase: { _ in nil }
        )
        let logins = await recorder.logins
        XCTAssertEqual(password(logins.first?.authentication), "saved-secret")
    }

    func testFailureNamesTheStep() async throws {
        do {
            _ = try await ServerConnectionTest.run(
                draft: draft(password: "typed"),
                container: try makeContainer(),
                secureStore: storeWithSavedPassword,
                login: { _, _, _, _, _, progress in
                    progress(.authenticating)
                    throw SSHCoreError.connectionLost
                },
                requestPassphrase: { _ in nil }
            )
            XCTFail("The test should fail.")
        } catch let failure as ServerConnectionTest.Failure {
            XCTAssertEqual(failure.step, .signIn)
        }

        let timeout = SSHCoreError.timeout
        XCTAssertEqual(ServerConnectionTest.failedStep(for: timeout, reached: .connectingTransport), .host)
        XCTAssertEqual(
            ServerConnectionTest.failedStep(
                for: KnownHostsError.trustDenied(hostname: "prod.example.com", port: 22), reached: .authenticating
            ),
            .hostKey
        )
        XCTAssertEqual(ServerConnectionTest.failedStep(for: AuthResolutionError.missingPassword, reached: nil), .signIn)
        XCTAssertEqual(ServerConnectionTest.failedStep(for: AuthResolutionError.jumpHostNotFound("Prod"), reached: nil), .host)
    }

    private var storeWithSavedPassword: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { $0 == "saved" ? Data("saved-secret".utf8) : nil },
            presenceStatus: { $0 == "saved" ? .present : .missing },
            save: { _, _ in },
            saveSensitive: { _, _ in },
            delete: { _ in }
        )
    }
}
