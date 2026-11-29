import SwiftData
import XCTest
@testable import Termex

/// Every path that creates a saved server must respect `PremiumFeature.unlimitedServers`
/// (issue #30). These go through the shared `ServerProfileWriter` entry points.
@MainActor
final class ServerLimitEnforcementTests: XCTestCase {
    private let store = SecureStoreRecorder()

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

    private func profile(_ name: String) -> ServerProfile {
        ServerProfile(name: name, hostname: "\(name).example.com", port: 22, username: "root", authModeRaw: AuthMode.auto.rawValue)
    }

    private func draft(_ name: String) -> OnboardingServerDraft {
        OnboardingServerDraft(
            name: name, hostname: "\(name).example.com", port: 22, username: "root",
            password: "pw", authMode: .password, preferredKeyIDs: [], preferredCertificateIDs: [],
            identitiesOnly: false, portForwards: [], jumpHostID: nil
        )
    }

    private func count(_ context: ModelContext) throws -> Int {
        try context.fetchCount(FetchDescriptor<ServerProfile>())
    }

    private func seed(_ context: ModelContext, _ n: Int) throws {
        for i in 0..<n { context.insert(profile("seed\(i)")) }
        try context.save()
    }

    // MARK: EditServerView / Shared Servers / workspace add (all use save(.insert))

    func testFreeUserCanSaveUpToTheLimitThenIsRefused() throws {
        let context = try makeContext()
        for i in 0..<FreemiumPolicy.freeServerLimit {
            try ServerProfileWriter.save(draft("s\(i)"), mode: .insert, context: context, secureStore: store.adapter, access: .freeTier)
        }
        XCTAssertThrowsError(
            try ServerProfileWriter.save(draft("over"), mode: .insert, context: context, secureStore: store.adapter, access: .freeTier)
        ) { error in
            XCTAssertEqual(error as? ServerProfileWriterError, .serverLimitReached(requested: 1, remaining: 0))
        }
        XCTAssertEqual(try count(context), FreemiumPolicy.freeServerLimit)
    }

    func testRefusedInsertSavesNoSecret() throws {
        let context = try makeContext()
        try seed(context, FreemiumPolicy.freeServerLimit)
        XCTAssertThrowsError(
            try ServerProfileWriter.save(draft("over"), mode: .insert, context: context, secureStore: store.adapter, access: .freeTier)
        )
        XCTAssertTrue(store.savedIDs.isEmpty)
        XCTAssertEqual(store.writeLog, [], "the limit check must run before any secret is written")
    }

    // MARK: Entitlement still loading (D29: fail open)

    func testPendingEntitlementNeverRefusesAnyAddPath() throws {
        let context = try makeContext()
        try seed(context, FreemiumPolicy.freeServerLimit)
        let pending = ServerLimitAccess(isPro: false, entitlementSettled: false)
        XCTAssertEqual(pending, .pendingEntitlement)
        XCTAssertFalse(pending.enforcesLimit)

        XCTAssertTrue(ServerProfileWriter.hasRoom(forNew: 5, context: context, access: pending))
        try ServerProfileWriter.save(draft("third"), mode: .insert, context: context, secureStore: store.adapter, access: pending)
        XCTAssertEqual(try ServerProfileWriter.insertImported([profile("tail1"), profile("tail2")], context: context, access: pending), 2)
        XCTAssertEqual(try ServerProfileWriter.insertImported([profile("quick")], context: context, access: pending), 1)
        XCTAssertEqual(try count(context), FreemiumPolicy.freeServerLimit + 4)
    }

    func testOnlySettledNonProEnforcesTheLimit() {
        XCTAssertEqual(ServerLimitAccess(isPro: false, entitlementSettled: true), .freeTier)
        XCTAssertTrue(ServerLimitAccess.freeTier.enforcesLimit)
        XCTAssertEqual(ServerLimitAccess(isPro: true, entitlementSettled: false), .unlimited)
        XCTAssertEqual(ServerLimitAccess(isPro: true, entitlementSettled: true), .unlimited)
        XCTAssertFalse(ServerLimitAccess.unlimited.enforcesLimit)
    }

    func testProUserIsNotLimited() throws {
        let context = try makeContext()
        try seed(context, FreemiumPolicy.freeServerLimit + 3)
        try ServerProfileWriter.save(draft("more"), mode: .insert, context: context, secureStore: store.adapter, access: .unlimited)
        XCTAssertEqual(try count(context), FreemiumPolicy.freeServerLimit + 4)
    }

    func testEditingExistingServerIsNeverGated() throws {
        let context = try makeContext()
        try seed(context, FreemiumPolicy.freeServerLimit + 1) // already over, e.g. a lapsed trial
        let existing = try XCTUnwrap(try context.fetch(FetchDescriptor<ServerProfile>()).first)
        try ServerProfileWriter.save(draft("renamed"), mode: .update(existing), context: context, secureStore: store.adapter, access: .freeTier)
        XCTAssertEqual(existing.name, "renamed")
    }

    func testHasRoomMatchesWriterDecision() throws {
        let context = try makeContext()
        try seed(context, FreemiumPolicy.freeServerLimit - 1)
        XCTAssertTrue(ServerProfileWriter.hasRoom(context: context, access: .freeTier))
        XCTAssertFalse(ServerProfileWriter.hasRoom(forNew: 2, context: context, access: .freeTier))
        XCTAssertTrue(ServerProfileWriter.hasRoom(forNew: 50, context: context, access: .unlimited))
        XCTAssertTrue(ServerProfileWriter.hasRoom(context: try makeContext(), access: .unlimited))
        try seed(context, 1)
        XCTAssertFalse(ServerProfileWriter.hasRoom(context: context, access: .freeTier))
    }

    // MARK: Tailnet import / Quick Connect (batch)

    func testTailnetBatchThatExceedsAllowanceImportsNothing() throws {
        let context = try makeContext()
        try seed(context, 1) // one slot left
        let batch = [profile("a"), profile("b"), profile("c")]
        XCTAssertThrowsError(try ServerProfileWriter.insertImported(batch, context: context, access: .freeTier)) { error in
            XCTAssertEqual(error as? ServerProfileWriterError, .serverLimitReached(requested: 3, remaining: 1))
            XCTAssertTrue(error.localizedDescription.contains("1 more server"))
        }
        XCTAssertEqual(try count(context), 1)
        try context.save()
        XCTAssertEqual(try count(context), 1)
    }

    func testTailnetBatchThatFitsIsImported() throws {
        let context = try makeContext()
        XCTAssertEqual(try ServerProfileWriter.insertImported([profile("a"), profile("b")], context: context, access: .freeTier), 2)
        XCTAssertEqual(try count(context), 2)
    }

    func testTailnetBatchIsUnlimitedForPro() throws {
        let context = try makeContext()
        let batch = (0..<10).map { profile("p\($0)") }
        XCTAssertEqual(try ServerProfileWriter.insertImported(batch, context: context, access: .unlimited), 10)
    }

    func testQuickConnectSingleInsertIsRefusedAtTheLimit() throws {
        let context = try makeContext()
        try seed(context, FreemiumPolicy.freeServerLimit)
        XCTAssertThrowsError(try ServerProfileWriter.insertImported([profile("quick")], context: context, access: .freeTier))
        XCTAssertEqual(try count(context), FreemiumPolicy.freeServerLimit)
    }

    func testFailedCommitRollsBackBatch() throws {
        struct Boom: Error {}
        let context = try makeContext()
        XCTAssertThrowsError(
            try ServerProfileWriter.insertImported([profile("a")], context: context, access: .freeTier, commit: { _ in throw Boom() })
        )
        XCTAssertEqual(try count(context), 0)
    }

    func testCustomJumpHostCountsAsASecondServer() throws {
        let context = try makeContext()
        try seed(context, 1) // one slot left, but server + new jump host need two
        var withJump = draft("target")
        withJump.customJumpHost = OnboardingJumpHostDraft(
            name: "bastion", hostname: "bastion.example.com", port: 22, username: "root",
            password: "pw", authMode: .password, preferredKeyIDs: [], preferredCertificateIDs: [], identitiesOnly: false
        )
        XCTAssertThrowsError(
            try ServerProfileWriter.save(withJump, mode: .insert, context: context, secureStore: store.adapter, access: .freeTier)
        ) { error in
            XCTAssertEqual(error as? ServerProfileWriterError, .serverLimitReached(requested: 2, remaining: 1))
        }
        XCTAssertEqual(try count(context), 1)
        XCTAssertTrue(store.savedIDs.isEmpty)
        XCTAssertEqual(store.writeLog, [], "the limit check must run before any secret is written")

        let fresh = try makeContext() // empty store: exactly fits the free limit
        try ServerProfileWriter.save(withJump, mode: .insert, context: fresh, secureStore: store.adapter, access: .freeTier)
        XCTAssertEqual(try count(fresh), 2)
    }

    func testExistingCustomJumpHostDoesNotNeedASecondSlot() throws {
        let context = try makeContext()
        context.insert(ServerProfile(name: "bastion", hostname: "bastion.example.com", port: 22, username: "root", authModeRaw: AuthMode.auto.rawValue))
        try context.save()
        var withJump = draft("target")
        withJump.customJumpHost = OnboardingJumpHostDraft(
            name: "bastion", hostname: "bastion.example.com", port: 22, username: "root",
            password: "pw", authMode: .password, preferredKeyIDs: [], preferredCertificateIDs: [], identitiesOnly: false
        )
        try ServerProfileWriter.save(withJump, mode: .insert, context: context, secureStore: store.adapter, access: .freeTier)
        XCTAssertEqual(try count(context), 2)
    }

    func testRemainingSlotsPolicy() {
        XCTAssertEqual(FreemiumPolicy.remainingServerSlots(isPro: false, currentServerCount: 0), FreemiumPolicy.freeServerLimit)
        XCTAssertEqual(FreemiumPolicy.remainingServerSlots(isPro: false, currentServerCount: 99), 0)
        XCTAssertEqual(FreemiumPolicy.remainingServerSlots(isPro: true, currentServerCount: 99), Int.max)
    }
}

private final class SecureStoreRecorder: @unchecked Sendable {
    private(set) var savedPayloads: [String: Data] = [:]
    /// Every write, in order, never pruned by delete: catches a write-then-delete on refusal.
    private(set) var writeLog: [String] = []
    var savedIDs: [String] { Array(savedPayloads.keys) }

    var adapter: SecureStoreAdapter {
        SecureStoreAdapter(
            read: { [weak self] id in self?.savedPayloads[id] },
            presenceStatus: { [weak self] id in self?.savedPayloads[id] == nil ? .missing : .present },
            save: { [weak self] id, data in self?.writeLog.append(id); self?.savedPayloads[id] = data },
            saveSensitive: { [weak self] id, data in self?.writeLog.append(id); self?.savedPayloads[id] = data },
            delete: { [weak self] id in self?.savedPayloads.removeValue(forKey: id) }
        )
    }
}
