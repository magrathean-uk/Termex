import Foundation
import SSHCore
import SwiftData
import XCTest
@testable import Termex

/// Servers that were saved while Termex had Mosh.
@MainActor
final class RemovedMoshTests: XCTestCase {
    func testSavingTheServerInItsFormClearsTheStoredValue() throws {
        let context = try ArchiveImportFixture.makeContext()
        let store = ArchiveImportMemoryStore()
        store.seed("password", "secret")
        let server = ServerProfile(
            name: "Old", hostname: "host.example", port: 2222, username: "deploy", passwordKeychainID: "password",
            usePersistentTmux: true, connectionTransportRaw: ConnectionTransport.removedMoshRawValue
        )
        context.insert(server)
        try context.save()

        // The form starts from the resolved transport.
        var draft = OnboardingServerDraft(
            name: server.name, hostname: server.hostname, port: server.port, username: server.username,
            password: "", authMode: .password, preferredKeyIDs: [], preferredCertificateIDs: [],
            identitiesOnly: false, portForwards: [], jumpHostID: nil
        )
        draft.usePersistentTmux = true
        draft.connectionTransport = server.connectionTransport
        try ServerProfileWriter.save(
            draft, mode: .update(server), context: context, secureStore: store.adapter, configLookup: { _ in nil }
        )

        XCTAssertNil(server.connectionTransportRaw)
        XCTAssertEqual(server.connectionTransport, .ssh)
        XCTAssertEqual(server.port, 2222)
        XCTAssertTrue(server.usePersistentTmux)
    }

    func testAServerWithAJumpHostResolvesToAnSSHPlanThroughIt() async throws {
        let context = try ArchiveImportFixture.makeContext()
        let store = ArchiveImportMemoryStore()
        store.seed("password", "secret")
        let jumpHost = ServerProfile(
            name: "Jump", hostname: "jump.example", username: "jump", passwordKeychainID: "password"
        )
        let server = ServerProfile(
            name: "Old", hostname: "host.example", username: "deploy", passwordKeychainID: "password",
            jumpHostID: jumpHost.id, connectionTransportRaw: ConnectionTransport.removedMoshRawValue
        )
        context.insert(jumpHost)
        context.insert(server)
        try context.save()

        let plan = try await ConnectionResolver.resolve(
            snapshot: ServerSnapshot(server: server), context: context,
            keyResolver: KeyMaterialResolver(secureStore: store.adapter) { _ in nil }, secureStore: store.adapter,
            configStorage: makeSSHConfigFixture().storage
        )

        XCTAssertEqual(TerminalTransportRegistry(sshTransport: .live).transport(for: server).kind, .ssh)
        XCTAssertEqual(plan.host.hostname, "host.example")
        XCTAssertEqual(plan.proxyHops.map(\.host.hostname), ["jump.example"])
    }

    func testNoticeNeedsAServerThatUsedMosh() {
        let notice = RemovedMoshNotice(defaults: makeDefaults())
        let count = RemovedMoshNotice.serverCount(storedTransports: [nil, "local", "eternalTerminal"])

        XCTAssertEqual(count, 0)
        XCTAssertNil(notice.message(serverCount: count))
    }

    func testNoticeIsShownUntilItWasDismissed() {
        let defaults = makeDefaults()
        let notice = RemovedMoshNotice(defaults: defaults)
        let count = RemovedMoshNotice.serverCount(storedTransports: [nil, ConnectionTransport.removedMoshRawValue])

        XCTAssertNotNil(notice.message(serverCount: count))
        XCTAssertNotNil(notice.message(serverCount: count), "asking is not showing")
        notice.noteDismissed()
        XCTAssertNil(notice.message(serverCount: count))
        XCTAssertNil(RemovedMoshNotice(defaults: defaults).message(serverCount: 5))
    }

    func testNoticeCountsTheServers() {
        let notice = RemovedMoshNotice(defaults: makeDefaults())

        XCTAssertEqual(
            notice.message(serverCount: 1),
            "1 server that used Mosh now connects over SSH. Its other settings are the same. Sessions in tmux go on when the connection drops."
        )
        XCTAssertEqual(
            notice.message(serverCount: 3),
            "3 servers that used Mosh now connect over SSH. Their other settings are the same. Sessions in tmux go on when the connection drops."
        )
    }

    func testNoticeSaysWhenAgentForwardingIsOn() {
        func server(_ forwarding: Bool?) -> ServerSnapshot {
            ServerSnapshot(server: ServerProfile(
                name: "Old", hostname: "host.example", username: "deploy",
                connectionTransportRaw: ConnectionTransport.removedMoshRawValue, agentForwardingOverride: forwarding
            ))
        }
        XCTAssertTrue(RemovedMoshNotice.forwardsAgent([server(false), server(true)], config: { _ in nil }))
        XCTAssertTrue(RemovedMoshNotice.forwardsAgent([server(nil)], config: { _ in true }))
        XCTAssertFalse(RemovedMoshNotice.forwardsAgent([server(false)], config: { _ in true }), "the server's own value wins")
        XCTAssertFalse(RemovedMoshNotice.forwardsAgent([server(nil)], config: { _ in nil }))

        let notice = RemovedMoshNotice(defaults: makeDefaults())
        XCTAssertEqual(
            notice.message(serverCount: 1, forwardsAgent: true),
            "1 server that used Mosh now connects over SSH. Its other settings are the same. Agent forwarding, where it is on, now lasts for the whole session. Sessions in tmux go on when the connection drops."
        )
    }

    @MainActor
    func testOnlyOneWindowShowsTheNotice() {
        let first = RemovedMoshNoticeTurn()
        var second: RemovedMoshNoticeTurn? = RemovedMoshNoticeTurn()
        XCTAssertTrue(first.take())
        XCTAssertEqual(second?.take(), false)
        second?.giveBack()
        XCTAssertEqual(second?.take(), false, "a window gives back only its own turn")

        first.giveBack()
        XCTAssertEqual(second?.take(), true)
        XCTAssertFalse(first.take())
        second = nil // iOS closed that window
        XCTAssertTrue(first.take())
        first.giveBack()
    }

    private func makeDefaults() -> DefaultsAdapter {
        let flags = Flags()
        var defaults = DefaultsAdapter.live
        defaults.bool = { flags.value($0) }
        defaults.setBool = { flags.set($0, $1) }
        return defaults
    }
}

private final class Flags: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: Bool] = [:]

    func value(_ key: String) -> Bool { lock.withLock { values[key] ?? false } }
    func set(_ value: Bool, _ key: String) { lock.withLock { values[key] = value } }
}
