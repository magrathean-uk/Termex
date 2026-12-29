import ConfigKit
import Foundation

/// Display lookup for one group of selected keys. Keep the first synced copy of each ID.
struct ServerFormCertificateLookup {
    private let byID: [UUID: CertificateRecord]

    init(_ certificates: [CertificateRecord]) {
        byID = Dictionary(certificates.lazy.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    func names(for key: KeyRecord) -> [String] {
        key.certificateIDs.compactMap { byID[$0]?.displayName }
    }
}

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

/// The host, user and port fields of a server form.
struct ServerAddressInput: Equatable {
    var hostname: String
    var username: String
    var portText: String

    /// Moves the parts of a destination that was pasted into the host field, such as
    /// root@10.0.0.5:2222, into their own fields. Returns a message when the user has to act first.
    mutating func splitPastedDestination() -> String? {
        guard !hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let pasted: QuickConnectRequest
        switch QuickConnectParser.evaluateHostField(hostname) {
        case let .success(request): pasted = request
        case let .failure(error): return error.errorDescription
        }

        let user = username.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pastedUser = pasted.username, !user.isEmpty, pastedUser != user {
            return "The host field names the user \(pastedUser), but the user name is \(user). Remove one of them."
        }
        let port = portText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let pastedPort = pasted.port, !["", String(QuickConnectTarget.defaultPort), String(pastedPort)].contains(port) {
            return "The host field names port \(pastedPort), but the port is \(port). Remove one of them."
        }

        hostname = pasted.hostname
        username = pasted.username ?? username
        portText = pasted.port.map { String($0) } ?? portText
        return pasted.droppedPassword
            ? "Termex removed a password from the host field. Enter it under Password if this server needs it."
            : nil
    }
}

/// The keepalive override of a server. An empty field means the global setting.
enum ServerKeepAliveInput {
    static let range = 5 ... 3_600

    /// `stored` is the value saved with the server. One from before this check can be outside the
    /// range. It must not block other changes; `interval(_:)` makes it harmless.
    static func message(_ text: String, stored: Int? = nil) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != stored.map({ String($0) }) else { return nil }
        if let seconds = Int(trimmed), range.contains(seconds) { return nil }
        return "Keepalive must be from 5 to 3600 seconds, or empty for the global setting."
    }

    /// A saved override as the connection uses it. An old 0 means no keepalive for this server.
    static func interval(_ stored: Int) -> TimeInterval? {
        guard stored > 0 else { return nil }
        return TimeInterval(min(max(stored, range.lowerBound), range.upperBound))
    }
}

enum ServerKeySelection {
    /// The ticked keys only. Stored keys keep their order, and new ones follow in list order.
    static func ordered(_ selected: Set<String>, stored: [String], listed: [String]) -> [String] {
        var seen: Set<String> = []
        return (stored + listed + selected.sorted()).filter { selected.contains($0) && seen.insert($0).inserted }
    }

    /// The keys to tick once a login mode is chosen: the Default Key of the settings when a new
    /// server has none yet and that key is still listed.
    static func preselecting(
        _ defaultKeyID: String?,
        in selected: Set<String>,
        authMode: AuthMode,
        isNewServer: Bool,
        listed: [String]
    ) -> Set<String> {
        guard isNewServer, authMode != .password, selected.isEmpty,
              let defaultKeyID, listed.contains(defaultKeyID) else { return selected }
        return [defaultKeyID]
    }
}

/// A server stores the ids and the texts of its startup snippets without a link between the two.
/// An id without a snippet on this device (after an archive import, before a sync or after a
/// deletion) stands for the stored texts that no snippet here accounts for.
struct StartupSnippetSelection {
    var storedIDs: Set<UUID>
    var storedCommands: [String]
    /// The snippets on this device in the order in which they run.
    var local: [(id: UUID, command: String)]

    func missingIDs(in selected: Set<UUID>) -> Set<UUID> {
        selected.subtracting(local.map { $0.id })
    }

    func missingCommands(in selected: Set<UUID>) -> [String] {
        guard !missingIDs(in: selected).isEmpty else { return [] }
        let known = Set(local.filter { storedIDs.contains($0.id) }.map { trimmed($0.command) })
        return storedCommands.filter { !known.contains(trimmed($0)) }
    }

    func commands(for selected: Set<UUID>) -> [String] {
        let missing = missingCommands(in: selected)
        if !missing.isEmpty, selected == storedIDs {
            return storedCommands
        }
        return missing + local.filter { selected.contains($0.id) }.map { $0.command }
    }

    /// The commands to store once the snippet `id` has a new command, or is gone when that is nil.
    /// `local` still holds the snippet as it was, so its old text is not taken for a missing one.
    func commands(changing id: UUID, to command: String?) -> [String] {
        missingCommands(in: storedIDs) + local.filter { storedIDs.contains($0.id) }.compactMap {
            $0.id == id ? command : $0.command
        }
    }

    private func trimmed(_ command: String) -> String {
        command.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The form fields that an SSH config entry can fill in, shared by onboarding and Edit Server.
struct SSHConfigFormFields: Equatable {
    var name: String
    var hostname: String
    var port: String
    var username: String
    var authMode: AuthMode
    var keyIDs: Set<String>
    var identitiesOnly: Bool
    var portForwards: [PortForwardConfig]
    var jumpHostID: UUID?

    /// Puts back each field that still holds the value which the last entry gave it. Not the jump host,
    /// because every entry sets that one.
    fileprivate func undoing(before: SSHConfigFormFields, after: SSHConfigFormFields) -> SSHConfigFormFields {
        var fields = self
        func restore<Value: Equatable>(_ field: WritableKeyPath<SSHConfigFormFields, Value>) {
            if fields[keyPath: field] == after[keyPath: field] {
                fields[keyPath: field] = before[keyPath: field]
            }
        }
        restore(\.name)
        restore(\.hostname)
        restore(\.port)
        restore(\.username)
        restore(\.authMode)
        restore(\.identitiesOnly)
        restore(\.portForwards)
        fields.keyIDs.subtract(after.keyIDs.subtracting(before.keyIDs))
        return fields
    }
}

/// Applies SSH config entries to a server form. What the last entry set is taken back first, so that
/// the settings of two hosts never mix, while a value that the user entered stays.
struct SSHConfigFormImport {
    private var last: (before: SSHConfigFormFields, after: SSHConfigFormFields)?

    /// Returns the new fields, and a message when the entry names a jump host that is not saved.
    mutating func apply(
        _ host: ResolvedHostConfig,
        to current: SSHConfigFormFields,
        availableServers: [ServerProfile],
        keys: [KeyRecord]
    ) -> (fields: SSHConfigFormFields, jumpHostMessage: String?) {
        let before = last.map { current.undoing(before: $0.before, after: $0.after) } ?? current
        var fields = before

        let alias = host.hostAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        if !alias.isEmpty {
            fields.name = alias
        }
        fields.hostname = host.hostName
        if let hostPort = host.port {
            fields.port = String(hostPort)
        }
        if let hostUser = host.user {
            fields.username = hostUser
        }
        if let configIdentitiesOnly = host.identitiesOnly {
            fields.identitiesOnly = configIdentitiesOnly
        }

        let configForwards = SSHConfigImportSupport.portForwards(from: host)
        if !configForwards.isEmpty {
            fields.portForwards = configForwards
        }

        let jumpResolution = SSHConfigImportSupport.jumpHostResolution(
            from: host.proxyJump,
            availableServers: availableServers
        )
        switch jumpResolution {
        case .resolved(let jumpID):
            fields.jumpHostID = jumpID
        case .unresolved, .noProxyJump:
            // Never keep the previous jump host: the entry names another one, or means a direct connection.
            fields.jumpHostID = nil
        }

        // Only for an explicit IdentityFile: the default names would tick a key that nobody chose.
        if !host.identityFiles.isEmpty {
            fields.keyIDs.formUnion(matchingImportedKeyIDs(for: host, records: keys))
            if fields.authMode == .password {
                fields.authMode = .key
            }
        }

        last = (before: before, after: fields)
        return (fields: fields, jumpHostMessage: jumpResolution.unresolvedMessage)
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
        var name: String
        var hostname: String
        var port: Int
        var username: String
        var authMode: AuthMode
        var password: String
        var keyIDs: [String]
        var certificateIDs: [UUID]
        var identitiesOnly: Bool
    }

    /// The name selects an SSH config entry, which can replace the host, port and user.
    var name: String
    var hostname: String
    var port: Int
    var username: String
    var authMode: AuthMode
    var password: String
    var keyIDs: [String]
    var certificateIDs: [UUID]
    var identitiesOnly: Bool
    var sshfpCheck: Bool?
    var jumpHostID: UUID?
    var customJump: Jump?

    init(_ draft: OnboardingServerDraft) {
        name = draft.name
        hostname = draft.hostname
        port = draft.port
        username = draft.username
        authMode = draft.authMode
        password = draft.password
        keyIDs = draft.preferredKeyIDs.sorted()
        certificateIDs = draft.preferredCertificateIDs.sorted { $0.uuidString < $1.uuidString }
        identitiesOnly = draft.identitiesOnly
        sshfpCheck = draft.sshfpCheckOverride
        jumpHostID = draft.jumpHostID
        customJump = draft.customJumpHost.map {
            Jump(
                name: $0.name,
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

    var isTesting: Bool { status.isTesting }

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

/// The inline file pickers on both server forms require UTF-8 text.
enum ServerFormFile {
    static func readUTF8TextOffMain(from url: URL) async throws -> String {
        try Task.checkCancellation()
        // A file provider can block while it fetches the file.
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try readUTF8Text(from: url) })
            }
        }
    }

    static func readUTF8Text(from url: URL) throws -> String {
        let hasAccess = url.startAccessingSecurityScopedResource()
        defer {
            if hasAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let data = try Data(contentsOf: url)
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "Termex.FileImport", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Imported file must be UTF-8 text."
            ])
        }
        return text
    }
}

/// Owns one picker request and its file read for a server form.
@MainActor
final class ServerFormFileImport {
    private let read: @Sendable (URL) async throws -> String
    private var requestID: UUID?
    private var task: Task<Void, Never>?

    init(read: @escaping @Sendable (URL) async throws -> String = ServerFormFile.readUTF8TextOffMain) {
        self.read = read
    }

    func begin() -> UUID {
        cancel()
        let id = UUID()
        requestID = id
        return id
    }

    /// Returns immediately so the picker can dismiss while the provider supplies the file.
    @discardableResult
    func load(
        _ url: URL,
        for id: UUID,
        completion: @escaping @MainActor (Result<String, any Error>) -> Void
    ) -> Task<Void, Never>? {
        guard requestID == id, task == nil else { return nil }
        let task = Task { [weak self, read] in
            let result: Result<String, any Error>
            do {
                result = .success(try await read(url))
            } catch {
                result = .failure(error)
            }
            // A file provider can finish a read even after cancellation.
            guard let self, !Task.isCancelled, self.requestID == id else { return }
            self.task = nil
            self.requestID = nil
            completion(result)
        }
        self.task = task
        return task
    }

    func cancel() {
        requestID = nil
        task?.cancel()
        task = nil
    }
}
