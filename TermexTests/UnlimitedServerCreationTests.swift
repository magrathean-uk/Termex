import SwiftData
import XCTest
@testable import Termex

@MainActor
final class UnlimitedServerCreationTests: XCTestCase {
    func testSavingMoreThanTwoServersIsAllowed() throws {
        let context = try makeContext()
        for index in 0..<5 {
            try ServerProfileWriter.save(
                draft("server-\(index)"),
                mode: .insert,
                context: context,
                secureStore: SecureStoreRecorder().adapter
            )
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ServerProfile>()), 5)
    }

    func testImportedServerBatchIsUnrestricted() throws {
        let context = try makeContext()
        let profiles = (0..<5).map { index in
            ServerProfile(name: "server-\(index)", hostname: "server-\(index).example", username: "root")
        }
        XCTAssertEqual(try ServerProfileWriter.insertImported(profiles, context: context), 5)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<ServerProfile>()), 5)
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

    private func draft(_ name: String) -> OnboardingServerDraft {
        OnboardingServerDraft(
            name: name, hostname: "\(name).example", port: 22, username: "root",
            password: "pw", authMode: .password, preferredKeyIDs: [], preferredCertificateIDs: [],
            identitiesOnly: false, portForwards: [], jumpHostID: nil
        )
    }
}

private final class SecureStoreRecorder: @unchecked Sendable {
    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { _ in nil },
            presenceStatus: { _ in .missing },
            save: { _, _ in },
            saveSensitive: { _, _ in },
            delete: { _ in }
        )
    }
}
