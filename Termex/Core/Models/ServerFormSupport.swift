import Foundation

/// Port entry shared by onboarding and Edit Server: plain digits, no grouping separators.
enum ServerPortInput {
    static let range = 1 ... 65_535

    /// Drops everything that is not an ASCII digit (grouping separators, signs, spaces, pasted text).
    static func digitsOnly(_ text: String) -> String {
        String(text.unicodeScalars.filter { $0.value >= 0x30 && $0.value <= 0x39 })
    }

    /// A valid port, or nil. Anything that is not purely digits is rejected rather than guessed at.
    static func parse(_ text: String) -> Int? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, digitsOnly(trimmed) == trimmed, let value = Int(trimmed) else { return nil }
        return range.contains(value) ? value : nil
    }
}

/// Essentials every server needs, shared by onboarding and Edit Server.
enum ServerEssentialsValidation {
    static func message(hostname: String, username: String, port: String) -> String? {
        let host = hostname.trimmingCharacters(in: .whitespacesAndNewlines)
        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !host.isEmpty, !user.isEmpty else {
            return "Host and username are required."
        }
        guard ServerPortInput.parse(port) != nil else {
            return "Port must be a number between 1 and 65535."
        }
        return nil
    }
}

/// Which groups of settings apply to a transport. Local profiles have no remote host.
struct ServerTransportCapabilities: Equatable {
    let showsRemoteEndpoint: Bool
    let showsAuthentication: Bool
    let showsJumpHost: Bool
    let showsPortForwarding: Bool
    let showsPersistentTmux: Bool
    let showsAgentForwarding: Bool
    let showsSSHOnlyTerminalOptions: Bool

    init(_ transport: ConnectionTransport) {
        let remote = transport != .local
        showsRemoteEndpoint = remote
        showsAuthentication = remote
        showsJumpHost = remote
        showsPortForwarding = remote
        showsPersistentTmux = remote
        showsAgentForwarding = remote
        showsSSHOnlyTerminalOptions = remote
    }
}

/// Binds a connection-test result to the exact draft it was run for.
struct OnboardingProbeFingerprint: Equatable {
    struct Jump: Equatable {
        var hostname: String
        var port: Int
        var username: String
        var authMode: AuthMode
        var password: String
        var keyIDs: [String]
        var certificateIDs: [UUID]
        var identitiesOnly: Bool
    }

    var hostname: String
    var port: Int
    var username: String
    var authMode: AuthMode
    var password: String
    var keyIDs: [String]
    var certificateIDs: [UUID]
    var identitiesOnly: Bool
    var jumpHostID: UUID?
    var customJump: Jump?

    init(_ draft: OnboardingServerDraft) {
        hostname = draft.hostname
        port = draft.port
        username = draft.username
        authMode = draft.authMode
        password = draft.password
        keyIDs = draft.preferredKeyIDs.sorted()
        certificateIDs = draft.preferredCertificateIDs.sorted { $0.uuidString < $1.uuidString }
        identitiesOnly = draft.identitiesOnly
        jumpHostID = draft.jumpHostID
        customJump = draft.customJumpHost.map {
            Jump(
                hostname: $0.hostname,
                port: $0.port,
                username: $0.username,
                authMode: $0.authMode,
                password: $0.password,
                keyIDs: $0.preferredKeyIDs.sorted(),
                certificateIDs: $0.preferredCertificateIDs.sorted { $0.uuidString < $1.uuidString },
                identitiesOnly: $0.identitiesOnly
            )
        }
    }
}

/// Holds the connection-test state. A result is shown only for the draft it was run against, and a
/// completion from a superseded run is ignored.
struct OnboardingProbeTracker: Equatable {
    private(set) var generation = 0
    private var status: OnboardingSSHProbeStatus = .idle
    private var fingerprint: OnboardingProbeFingerprint?

    /// The status to show for the draft as it stands now.
    func visibleStatus(for current: OnboardingProbeFingerprint?) -> OnboardingSSHProbeStatus {
        guard let current, current == fingerprint else { return .idle }
        return status
    }

    /// Starts a run and returns the token its completion must present.
    mutating func begin(for draft: OnboardingProbeFingerprint) -> Int {
        generation += 1
        fingerprint = draft
        status = .testing
        return generation
    }

    /// Records a completion. Returns false, changing nothing, when the run was superseded.
    @discardableResult
    mutating func complete(generation token: Int, status newStatus: OnboardingSSHProbeStatus) -> Bool {
        guard token == generation else { return false }
        status = newStatus
        return true
    }

    /// Drops any shown or in-flight result. Late completions of earlier runs are then ignored.
    mutating func invalidate() {
        generation += 1
        fingerprint = nil
        status = .idle
    }

    /// Call when the draft changes. Keeps the result only if it still matches.
    mutating func draftChanged(to current: OnboardingProbeFingerprint?) {
        if fingerprint != nil, current != fingerprint {
            invalidate()
        }
    }
}
