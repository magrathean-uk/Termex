import ConfigKit
import Foundation
import NIOCore
import XCTest
@testable import Termex

final class ServerFormSupportTests: XCTestCase {
    func testCertificateSummaryKeepsFirstCopyAndKeyOrder() {
        let first = CertificateRecord(name: "First", certType: "A", publicKeyData: Data())
        let duplicate = CertificateRecord(id: first.id, name: "Copy", certType: "A", publicKeyData: Data())
        let other = CertificateRecord(name: "", certType: "B", publicKeyData: Data())
        let key = KeyRecord(name: "Example", keyType: "Example", keychainID: "example")
        let lookup = ServerFormCertificateLookup([first, duplicate, other])

        XCTAssertTrue(lookup.names(for: key).isEmpty)
        key.certificateIDs = [other.id, UUID(), first.id, other.id]
        XCTAssertEqual(lookup.names(for: key), ["B", "First", "B"])
        first.name = "Updated"
        XCTAssertEqual(lookup.names(for: key), ["B", "Updated", "B"])
    }

    private func draft(
        host: String = "example.test",
        port: Int = 22,
        user: String = "alice",
        keys: [String] = [],
        jumpHostID: UUID? = nil
    ) -> OnboardingServerDraft {
        OnboardingServerDraft(
            name: "Test",
            hostname: host,
            port: port,
            username: user,
            password: "pw",
            authMode: .password,
            preferredKeyIDs: keys,
            preferredCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHostID: jumpHostID
        )
    }

    private func fingerprint(_ draft: OnboardingServerDraft) -> OnboardingProbeFingerprint {
        OnboardingProbeFingerprint(draft)
    }

    // MARK: Probe tracking

    func testEarlierSuccessDoesNotDescribeEditedDraft() {
        var tracker = OnboardingProbeTracker()
        let original = fingerprint(draft())
        let token = tracker.begin(for: original)
        tracker.complete(generation: token, status: .success("Connected"))
        XCTAssertEqual(tracker.visibleStatus(for: original), .success("Connected"))

        for edited in [
            draft(host: "other.test"),
            draft(port: 2222),
            draft(user: "bob"),
            draft(keys: ["k1"]),
            draft(jumpHostID: UUID()),
        ] {
            XCTAssertEqual(tracker.visibleStatus(for: fingerprint(edited)), .idle)
        }
    }

    func testChangingDraftWhileTestingIgnoresLateCompletion() {
        var tracker = OnboardingProbeTracker()
        let token = tracker.begin(for: fingerprint(draft()))
        XCTAssertTrue(tracker.visibleStatus(for: fingerprint(draft())).isTesting)

        let edited = fingerprint(draft(host: "other.test"))
        tracker.draftChanged(to: edited)
        XCTAssertFalse(tracker.complete(generation: token, status: .success("late")))
        XCTAssertEqual(tracker.visibleStatus(for: edited), .idle)
        // Even after reverting the edit, the superseded result must not appear.
        XCTAssertEqual(tracker.visibleStatus(for: fingerprint(draft())), .idle)
    }

    func testNewerRunSupersedesOlderCompletion() {
        var tracker = OnboardingProbeTracker()
        let current = fingerprint(draft())
        let first = tracker.begin(for: current)
        let second = tracker.begin(for: current)
        XCTAssertFalse(tracker.complete(generation: first, status: .failure("old")))
        XCTAssertTrue(tracker.complete(generation: second, status: .success("new")))
        XCTAssertEqual(tracker.visibleStatus(for: current), .success("new"))
    }

    func testUnrelatedEditKeepsResult() {
        var tracker = OnboardingProbeTracker()
        let current = fingerprint(draft())
        let token = tracker.begin(for: current)
        tracker.complete(generation: token, status: .success("ok"))
        var edited = draft()
        edited.startupCommand = "uptime"
        edited.startupSnippetIDs = [UUID()]
        edited.startupSnippetCommands = ["printf synthetic"]
        edited.environmentVariables = StartupCommandPlan.parseEnvironmentLines("TERMEX_TEST=synthetic")
        tracker.draftChanged(to: fingerprint(edited))
        XCTAssertEqual(tracker.visibleStatus(for: fingerprint(edited)), .success("ok"))
    }

    func testRenameDropsResultBecauseTheNameSelectsAnSSHConfigEntry() {
        var tracker = OnboardingProbeTracker()
        let token = tracker.begin(for: fingerprint(draft()))
        tracker.complete(generation: token, status: .success("ok"))
        var renamed = draft()
        renamed.name = "work"
        XCTAssertEqual(tracker.visibleStatus(for: fingerprint(renamed)), .idle)
    }

    func testKeyOrderDoesNotChangeFingerprint() {
        XCTAssertEqual(fingerprint(draft(keys: ["a", "b"])), fingerprint(draft(keys: ["b", "a"])))
    }

    // MARK: File import

    @MainActor
    func testServerFormFileRequiresUTF8AndPreservesWhitespace() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let text = " café \r\n"
        try Data(text.utf8).write(to: url)
        XCTAssertEqual(try ServerFormFile.readUTF8Text(from: url), text)
        let providerText = try await ServerFormFile.readUTF8TextOffMain(from: url)
        XCTAssertEqual(providerText, text)

        try Data([0xff]).write(to: url)
        XCTAssertThrowsError(try ServerFormFile.readUTF8Text(from: url)) { error in
            XCTAssertEqual((error as NSError).domain, "Termex.FileImport")
            XCTAssertEqual((error as NSError).code, 1)
        }
    }

    private struct PendingIdentityRead: Sendable {
        let url: URL
        let result: CheckedContinuation<String, any Error>
    }

    @MainActor
    func testNewIdentitySelectionWinsWhileEarlierProviderIsStillReading() async throws {
        let (reads, started) = AsyncStream<PendingIdentityRead>.makeStream()
        let importer = ServerFormFileImport { url in
            try await withCheckedThrowingContinuation { result in
                started.yield(PendingIdentityRead(url: url, result: result))
            }
        }
        var next = reads.makeAsyncIterator()
        var imported: [String] = []
        let first = URL(fileURLWithPath: "/first")
        let second = URL(fileURLWithPath: "/second")

        let oldTask = try XCTUnwrap(importer.load(first, for: importer.begin()) { _ in
            XCTFail("The earlier read must not update the form")
        })
        let pendingFirst = await next.next()
        let firstRead = try XCTUnwrap(pendingFirst)
        XCTAssertEqual(firstRead.url, first)

        // The second request starts and can finish without the first read returning.
        let newTask = try XCTUnwrap(importer.load(second, for: importer.begin()) { result in
            switch result {
            case .success(let text): imported.append(text)
            case .failure(let error): XCTFail("Unexpected read failure: \(error)")
            }
        })
        let pendingSecond = await next.next()
        let secondRead = try XCTUnwrap(pendingSecond)
        XCTAssertEqual(secondRead.url, second)
        secondRead.result.resume(returning: "new key\n")
        await newTask.value
        firstRead.result.resume(returning: "old key\n")
        await oldTask.value
        XCTAssertEqual(imported, ["new key\n"])
    }

    @MainActor
    func testCancelledIdentityPickerCannotReportAFailureOrStartAnotherRead() async throws {
        let (reads, started) = AsyncStream<PendingIdentityRead>.makeStream()
        let importer = ServerFormFileImport { url in
            try await withCheckedThrowingContinuation { result in
                started.yield(PendingIdentityRead(url: url, result: result))
            }
        }
        var next = reads.makeAsyncIterator()
        let url = URL(fileURLWithPath: "/certificate")
        let request = importer.begin()
        let task = try XCTUnwrap(importer.load(url, for: request) { _ in
            XCTFail("A cancelled picker must not show an error")
        })
        let pending = await next.next()
        let read = try XCTUnwrap(pending)
        importer.cancel()
        read.result.resume(throwing: CocoaError(.fileReadNoPermission))
        await task.value

        XCTAssertNil(importer.load(url, for: request) { _ in XCTFail("A stale picker must not start another read") })
    }

    // MARK: Ports

    func testPortInputIsPlainDigits() {
        XCTAssertEqual(ServerPortInput.digitsOnly("2,222"), "2222")
        XCTAssertEqual(ServerPortInput.digitsOnly("٢٢"), "")
        XCTAssertEqual(ServerPortInput.parse("2222"), 2222)
        XCTAssertNil(ServerPortInput.parse("2,222"))
        XCTAssertNil(ServerPortInput.parse("+22"))
        XCTAssertNil(ServerPortInput.parse("0"))
        XCTAssertNil(ServerPortInput.parse("65536"))
        XCTAssertNil(ServerPortInput.parse(""))
    }

    func testEssentialsValidation() {
        XCTAssertNil(ServerEssentialsValidation.message(hostname: "h", username: "u", port: "22"))
        XCTAssertNotNil(ServerEssentialsValidation.message(hostname: " ", username: "u", port: "22"))
        XCTAssertNotNil(ServerEssentialsValidation.message(hostname: "h", username: "u", port: "x"))
    }

    // MARK: Pasted destinations

    func testPastedDestinationFillsItsOwnFields() {
        var address = ServerAddressInput(hostname: " root@10.0.0.5:2222 ", username: "", portText: "22")
        XCTAssertNil(address.splitPastedDestination())
        XCTAssertEqual(address, ServerAddressInput(hostname: "10.0.0.5", username: "root", portText: "2222"))

        address = ServerAddressInput(hostname: "[2001:db8::1]", username: "root", portText: "2222")
        XCTAssertNil(address.splitPastedDestination())
        XCTAssertEqual(address, ServerAddressInput(hostname: "2001:db8::1", username: "root", portText: "2222"))
    }

    func testHostFieldKeepsIPv6AddressThatEndsLikeAPort() {
        let original = ServerAddressInput(hostname: "2001:db8::1:2222", username: "root", portText: "22")
        var address = original
        XCTAssertNil(address.splitPastedDestination())
        XCTAssertEqual(address, original)
    }

    func testPastedDestinationNeverReplacesTypedFields() {
        for original in [
            ServerAddressInput(hostname: "root@h", username: "admin", portText: "22"),
            ServerAddressInput(hostname: "h:2222", username: "admin", portText: "2200"),
            ServerAddressInput(hostname: "no such host", username: "admin", portText: "22"),
        ] {
            var address = original
            XCTAssertNotNil(address.splitPastedDestination(), original.hostname)
            XCTAssertEqual(address, original)
        }
    }

    func testPasswordInHostFieldIsRemovedAndReported() throws {
        var address = ServerAddressInput(hostname: "ssh://root:secret@h", username: "", portText: "22")
        let message = try XCTUnwrap(address.splitPastedDestination())
        XCTAssertFalse(message.contains("secret"))
        XCTAssertEqual(address, ServerAddressInput(hostname: "h", username: "root", portText: "22"))
        XCTAssertNil(address.splitPastedDestination())
    }

    // MARK: Keepalive

    func testKeepAliveOutsideTheRangeIsRefused() {
        for text in ["", "5", "3600"] {
            XCTAssertNil(ServerKeepAliveInput.message(text), text)
        }
        for text in ["0", "4", "3601", "99999999999999999999"] {
            XCTAssertNotNil(ServerKeepAliveInput.message(text), text)
        }
    }

    func testOldKeepAliveOutsideTheRangeDoesNotBlockOtherChanges() {
        XCTAssertNil(ServerKeepAliveInput.message("2", stored: 2))
        XCTAssertNotNil(ServerKeepAliveInput.message("3", stored: 2))
        XCTAssertNotNil(ServerKeepAliveInput.message("0", stored: nil))
        XCTAssertEqual([0, 2, 5, 60, 7200].map(ServerKeepAliveInput.interval), [nil, 5, 5, 60, 3600])
    }

    // MARK: Keys and snippets

    func testOnlyTickedKeysAreSavedInAStableOrder() {
        XCTAssertEqual(
            ServerKeySelection.ordered(
                ["new", "first", "second"],
                stored: ["second", "unticked", "first"],
                listed: ["first", "id_ed25519", "new", "second"]
            ),
            ["second", "first", "new"]
        )
    }

    /// The first-run setup keeps the keys as sets. "gone" is a key that is no longer listed.
    func testTheDraftsOfTheFirstRunSetupHaveTheKeysInListOrder() throws {
        let listed = (0..<20).map { "key-\($0)" }
        for _ in 0..<20 {
            func fields(_ keys: [String]) -> ServerProfileDraftBuilder.JumpHostFields {
                .init(
                    name: "", hostname: "jump.example.com", port: "22", username: "jump", password: "", authMode: .key,
                    selectedKeyIDs: keys, selectedCertificateIDs: [], identitiesOnly: false
                )
            }
            let builder = ServerProfileDraftBuilder(
                name: "", hostname: "server.example.com", port: "22", username: "root", password: "", authMode: .key,
                selectedKeyIDs: (listed + ["gone"]).shuffled(), selectedCertificateIDs: [], identitiesOnly: false,
                portForwards: [], jumpHost: .custom(fields(Array(listed.prefix(10)).shuffled()))
            )
            let draft = try XCTUnwrap(builder.orderingKeys(listed: listed).makeDraft())
            XCTAssertEqual(draft.preferredKeyIDs, listed + ["gone"])
            XCTAssertEqual(draft.customJumpHost?.preferredKeyIDs, Array(listed.prefix(10)))
        }
    }

    func testDefaultKeyIsTickedOnlyForANewServerWithoutKeys() {
        func ticked(
            _ selected: Set<String> = [], mode: AuthMode = .key, isNew: Bool = true, defaultKeyID: String? = "default"
        ) -> Set<String> {
            ServerKeySelection.preselecting(
                defaultKeyID, in: selected, authMode: mode, isNewServer: isNew, listed: ["default", "other"]
            )
        }
        XCTAssertEqual(ticked(), ["default"])
        XCTAssertEqual(ticked(mode: .auto), ["default"])
        XCTAssertEqual(ticked(["other"]), ["other"])
        XCTAssertEqual(ticked(mode: .password), [])
        XCTAssertEqual(ticked(isNew: false), [])
        XCTAssertEqual(ticked(defaultKeyID: "deleted"), [])
    }

    func testCommandsOfSnippetsMissingOnThisDeviceAreKept() {
        let missing = UUID()
        let present = UUID()
        let added = UUID()
        let selection = StartupSnippetSelection(
            storedIDs: [missing, present],
            storedCommands: ["cd /srv", "uptime"],
            local: [(id: present, command: "cd /srv"), (id: added, command: "ls")]
        )
        XCTAssertEqual(selection.commands(for: [missing, present]), ["cd /srv", "uptime"])
        XCTAssertEqual(selection.commands(for: [missing, present, added]), ["uptime", "cd /srv", "ls"])
        XCTAssertEqual(selection.missingCommands(in: [missing, present]), ["uptime"])
        // Removing them in the form drops the missing ids from the selection.
        XCTAssertEqual(selection.missingIDs(in: [missing, present]), [missing])
        XCTAssertEqual(selection.commands(for: [present]), ["cd /srv"])
    }

    // MARK: SSH config entries

    private let emptyFields = SSHConfigFormFields(
        name: "",
        hostname: "",
        port: "22",
        username: "",
        authMode: .password,
        keyIDs: [],
        identitiesOnly: false,
        portForwards: [],
        jumpHostID: nil
    )

    func testSecondConfigEntryKeepsNothingOfTheFirst() {
        let jump = ServerProfile(name: "jump", hostname: "jump.example", username: "ops")
        let key = KeyRecord(name: "work", keyType: "ed25519", keychainID: "work")
        let first = ResolvedHostConfig(
            hostAlias: "a",
            hostName: "a.example",
            user: "alice",
            port: 2222,
            identityFiles: ["~/.ssh/work"],
            identitiesOnly: true,
            proxyJump: ["jump.example"],
            dynamicForwards: [SSHForwardSpec(kind: .dynamic, bindAddress: "127.0.0.1", bindPort: 1080)]
        )
        var configImport = SSHConfigFormImport()
        let afterFirst = configImport.apply(first, to: emptyFields, availableServers: [jump], keys: [key]).fields
        XCTAssertEqual(afterFirst.port, "2222")
        XCTAssertEqual(afterFirst.jumpHostID, jump.id)
        XCTAssertEqual(afterFirst.authMode, .key)
        XCTAssertEqual(afterFirst.keyIDs, ["work"])
        XCTAssertEqual(afterFirst.portForwards.count, 1)

        let second = ResolvedHostConfig(hostAlias: "b", hostName: "b.example")
        let afterSecond = configImport.apply(second, to: afterFirst, availableServers: [jump], keys: [key]).fields
        var expected = emptyFields
        expected.name = "b"
        expected.hostname = "b.example"
        XCTAssertEqual(afterSecond, expected)
    }

    func testConfigEntryKeepsWhatTheUserEntered() {
        var current = emptyFields
        current.port = "2200"
        var configImport = SSHConfigFormImport()
        let first = ResolvedHostConfig(hostAlias: "a", hostName: "a.example", user: "alice")
        current = configImport.apply(first, to: current, availableServers: [], keys: []).fields
        XCTAssertEqual(current.port, "2200")

        current.username = "bob"
        let second = ResolvedHostConfig(hostAlias: "b", hostName: "b.example")
        current = configImport.apply(second, to: current, availableServers: [], keys: []).fields
        XCTAssertEqual(current.port, "2200")
        XCTAssertEqual(current.username, "bob")
    }

    /// D37: an entry without a jump host means a direct connection, whatever the form had before.
    func testConfigEntryWithoutJumpHostMeansDirect() {
        let jump = ServerProfile(name: "jump", hostname: "jump.example", username: "ops")
        let earlier = ServerProfile(name: "earlier", hostname: "earlier.example", username: "ops")
        let servers = [earlier, jump]
        let direct = ResolvedHostConfig(hostAlias: "direct", hostName: "direct.example")
        let unmatched = ResolvedHostConfig(hostAlias: "a", hostName: "a.example", proxyJump: ["unknown.example"])
        let matched = ResolvedHostConfig(hostAlias: "b", hostName: "b.example", proxyJump: ["jump.example"])

        for selected in [nil, earlier.id] {
            for entries in [[direct], [unmatched, direct], [matched, direct], [matched, unmatched, direct]] {
                var fields = emptyFields
                fields.username = "bob"
                fields.jumpHostID = selected
                var configImport = SSHConfigFormImport()
                var message: String?
                for entry in entries {
                    (fields, message) = configImport.apply(entry, to: fields, availableServers: servers, keys: [])
                }
                XCTAssertNil(fields.jumpHostID, "\(entries.map(\.hostAlias)), selected before: \(selected != nil)")
                XCTAssertNil(message)
                XCTAssertEqual(fields.username, "bob")
            }

            // The entry after a direct one still selects its own jump host, or asks for one.
            var fields = emptyFields
            fields.jumpHostID = selected
            var configImport = SSHConfigFormImport()
            fields = configImport.apply(direct, to: fields, availableServers: servers, keys: []).fields
            fields = configImport.apply(matched, to: fields, availableServers: servers, keys: []).fields
            XCTAssertEqual(fields.jumpHostID, jump.id)
            let last = configImport.apply(unmatched, to: fields, availableServers: servers, keys: [])
            XCTAssertNil(last.fields.jumpHostID)
            XCTAssertNotNil(last.jumpHostMessage)
        }
    }

    func testOnboardingJumpHostModeFollowsTheConfigEntry() {
        XCTAssertEqual(JumpHostMode(configJumpHostID: nil), .direct)
        XCTAssertEqual(JumpHostMode(configJumpHostID: UUID()), .existing)
    }

    func testConfigEntryWithoutIdentityFileTicksNoDefaultKey() {
        let key = KeyRecord(name: "id_ed25519", keyType: "ed25519", keychainID: "id_ed25519")
        var configImport = SSHConfigFormImport()
        let fields = configImport.apply(
            ResolvedHostConfig(hostAlias: "a", hostName: "a.example"),
            to: emptyFields,
            availableServers: [],
            keys: [key]
        ).fields
        XCTAssertEqual(fields.keyIDs, [])
        XCTAssertEqual(fields.authMode, .password)
    }

    // MARK: Connection errors

    func testMissingPasswordOffersThePasswordField() {
        XCTAssertEqual(
            SSHDiagnostic.from(AuthResolutionError.missingPassword).autoFix,
            .retryWithPassword(password: "")
        )
    }

    func testRefusedUnreachableAndUnresolvedConnectionsStayDistinct() {
        let refused = SSHDiagnostic.from(IOError(errnoCode: ECONNREFUSED, reason: "connect"))
        XCTAssertEqual(refused.title, "Connection Refused")
        XCTAssertEqual(refused.kind, .refused)

        for code in [ENETUNREACH, EHOSTUNREACH] {
            let unreachable = SSHDiagnostic.from(IOError(errnoCode: code, reason: "connect"))
            XCTAssertEqual(unreachable.title, "Host Unreachable", "errno \(code)")
            XCTAssertEqual(unreachable.kind, .general, "errno \(code)")
        }

        // Only SwiftNIO can create the `NIOConnectionError` for a failed lookup, so this passes its parts.
        let unresolved = SSHDiagnostic.fromConnect(
            lookupError: SocketAddressError.unknown(host: "missing.example", port: 22),
            attemptErrors: []
        )
        XCTAssertEqual(unresolved.title, "Host Not Found")
        XCTAssertEqual(unresolved.kind, .general)
    }

    func testConnectFailureNamesTheMostUsefulCause() {
        let noRoute = IOError(errnoCode: ENETUNREACH, reason: "connect")
        let refused = IOError(errnoCode: ECONNREFUSED, reason: "connect")
        XCTAssertEqual(
            SSHDiagnostic.fromConnect(lookupError: nil, attemptErrors: [noRoute, refused]).title,
            "Connection Refused"
        )
        XCTAssertEqual(SSHDiagnostic.fromConnect(lookupError: nil, attemptErrors: [noRoute]).title, "Host Unreachable")
        XCTAssertEqual(
            SSHDiagnostic.fromConnect(lookupError: URLError(.cannotFindHost), attemptErrors: []).title,
            "Host Not Found"
        )
    }

    func testSSHFPMismatchIsASecurityWarningWithoutAWayAround() {
        let diagnostic = SSHDiagnostic.from(SSHFPError.mismatch(hostname: "server.example"))
        XCTAssertEqual(diagnostic.title, "Host Key Mismatch in DNS")
        XCTAssertNil(diagnostic.autoFix)
    }

    func testDescribedErrorShowsItsOwnText() {
        XCTAssertEqual(
            SSHDiagnostic.from(EternalTerminalTransportDriver.NotSupportedError()).summary,
            EternalTerminalTransportDriver.NotSupportedError().errorDescription
        )
    }

    // MARK: Transport

    func testLocalProfileHidesSSHOnlyControls() {
        let local = ServerTransportCapabilities(.local)
        XCTAssertFalse(local.showsAuthentication)
        XCTAssertFalse(local.showsJumpHost)
        XCTAssertFalse(local.showsAgentForwarding)
        XCTAssertFalse(local.showsPersistentTmux)
        XCTAssertFalse(local.showsRemoteEndpoint)
        let ssh = ServerTransportCapabilities(.ssh)
        XCTAssertTrue(ssh.showsAuthentication && ssh.showsJumpHost && ssh.showsAgentForwarding && ssh.showsPersistentTmux)
    }

    func testLocalDraftKeepsTransportWithoutHostOrUser() {
        let builder = ServerProfileDraftBuilder(
            name: "Here",
            hostname: "",
            port: "22",
            username: "",
            password: "",
            authMode: .password,
            selectedKeyIDs: [],
            selectedCertificateIDs: [],
            identitiesOnly: false,
            portForwards: [],
            jumpHost: .direct,
            connectionTransport: .local,
            closeOnDisconnectOverride: true
        )
        let draft = builder.makeDraft()
        XCTAssertEqual(draft?.connectionTransport, .local)
        XCTAssertEqual(draft?.closeOnDisconnectOverride, true)

        var ssh = builder
        ssh.connectionTransport = .ssh
        XCTAssertNil(ssh.makeDraft())
    }
}
