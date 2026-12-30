import AgentKit
import ConfigKit
import Crypto
import NIOCore
import NIOPosix
@preconcurrency import NIOSSH
import Observation
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import UIKit
import os

func shouldAutoReconnectPersistentTmux(
    appInBackground: Bool,
    usePersistentTmux: Bool,
    pendingTmuxFailure: TmuxAttachResult?
) -> Bool {
    usePersistentTmux && !appInBackground && pendingTmuxFailure == nil
}

/// The network or the server could not be reached, which a later attempt can cure.
/// Credentials, host keys and settings need the user and are never retried.
func isTransientConnectionFailure(_ error: Error) -> Bool {
    if let error = SSHCoreError.reason(of: error) {
        switch error {
        case .timeout, .connectionLost, .invalidChannel:
            return true
        default:
            return false
        }
    }
    if let error = error as? NIOSSHError {
        return error.type == .tcpShutdown
    }
    return error is ChannelError || error is NIOConnectionError || error is IOError
}

/// The server's login banner as terminal output: whole line ends, and none of the
/// other control characters, which RFC 4252 advises to filter.
func terminalOutput(forBanner banner: String) -> [UInt8] {
    var text = ""
    for scalar in banner.unicodeScalars {
        if scalar == "\n" {
            text += "\r\n"
        } else if scalar == "\t" || scalar.properties.generalCategory != .control {
            text.unicodeScalars.append(scalar)
        }
    }
    if !text.hasSuffix("\r\n") {
        text += "\r\n"
    }
    return Array(text.utf8)
}

/// The explanation shown when the idle policy closes a quiet session.
func idleDisconnectStatusMessage(after timeout: TimeInterval) -> String {
    let minutes = max(1, Int((timeout / 60).rounded()))
    return "Disconnected after \(minutes) minute\(minutes == 1 ? "" : "s") of inactivity (Settings)"
}

func isTerminalDeviceAttributeResponse(_ data: ArraySlice<UInt8>) -> Bool {
    guard !data.isEmpty else { return false }
    let text = String(decoding: data, as: UTF8.self)
    return text == "\u{1b}[?65;4;1;2;6;21;22;17;28c"
        || text == "\u{1b}[>0;276;0c"
}

func shouldForwardTerminalGeneratedInput(
    now: Date,
    suppressTerminalDeviceAttributesUntil: Date,
    data: ArraySlice<UInt8>
) -> Bool {
    if now < suppressTerminalDeviceAttributesUntil, isTerminalDeviceAttributeResponse(data) {
        return false
    }
    return true
}

/// The terminal's own answer to a query, not something the user did. Mouse reports and
/// kitty key codes have the same shape, but they come from the user.
func isAutomaticTerminalReply(_ data: ArraySlice<UInt8>) -> Bool {
    guard LineModeEscape.isReplyOnly(data) else { return false }
    guard data.starts(with: [0x1B, 0x5B]) else { return true }
    let parameters = data.dropFirst(2)
    if parameters.first == UInt8(ascii: "<") || parameters.first == UInt8(ascii: "M") { return false }
    return data.last != UInt8(ascii: "u") || parameters.first == UInt8(ascii: "?")
}

/// What is typed into a new shell without tmux: the environment, then the commands. A leading
/// space keeps a line out of the history in every shell that honours it. Only the first line of
/// a command gets one, because in a later line it could change text or code.
func startupInput(environment: [ServerEnvironmentVariable], commands: [String]) -> String? {
    let exports = environment
        .sorted { $0.key < $1.key }
        .compactMap { StartupCommandPlan.script(environmentVariables: [$0], startupCommands: []) }
    let lines = exports + commands.compactMap { StartupCommandPlan.joinCommands([$0]) }
    return lines.isEmpty ? nil : lines.map { " " + $0 }.joined(separator: "\n") + "\n"
}

func inactiveForwardMessage(for forward: SSHForward) -> String {
    switch forward.kind {
    case .local:
        return "Forward became inactive: L \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
    case .remote:
        return "Forward became inactive: R \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
    case .dynamic:
        return "Forward became inactive: D \(forward.bindAddress):\(forward.bindPort)"
    }
}

func shouldClearForwardErrorAfterRecovery(activeForwards: [ForwardSession], recoveredIndex: Int) -> Bool {
    !activeForwards.enumerated().contains { index, forward in
        index != recoveredIndex && forward.hasIssue
    }
}

func forwardIssueMessage(for session: ForwardSession) -> String? {
    guard !session.isStoppedByUser else { return nil }
    let lastError = session.lastError?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    switch session.status {
    case .starting, .active:
        return nil
    case .inactive:
        switch lastError {
        case "", "Forward is no longer active.", "connection closed", "connection failed":
            return inactiveForwardMessage(for: session.forward)
        default:
            return lastError
        }
    case .error:
        return lastError.isEmpty ? nil : lastError
    }
}

func remainingForwardIssueMessage(activeForwards: [ForwardSession], excluding excludedID: UUID? = nil) -> String? {
    activeForwards
        .first(where: { $0.id != excludedID && $0.hasIssue })
        .flatMap(forwardIssueMessage(for:))
}

func retriedForwardFailureMessage(session: ForwardSession, forwardError: String?) -> String? {
    if let forwardError, !forwardError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return forwardError
    }
    if let lastError = session.lastError, !lastError.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return lastError
    }
    return nil
}

/// The rows that a reconnect starts again although no configuration names them.
func recoveredNonConfigForwards(from activeForwards: [ForwardSession]) -> [ForwardSession] {
    activeForwards.filter { $0.source != .config && $0.shouldAttemptRecovery }
}

@MainActor @Observable
final class TerminalSessionEngine {
    let server: ServerProfile
    let terminalController = TerminalController()

    var errorMessage: String?
    var connectionError: Error?
    private(set) var statusText: String?
    private(set) var lifecycleState: SessionLifecycleState = .idle
    private(set) var connectionPhase: ConnectionPhase = .idle
    private(set) var activeForwards: [ForwardSession] = []
    var forwardError: String?
    var passphrasePrompt: PassphrasePrompt?
    var passphraseEntry: String = ""
    private(set) var isConnected: Bool = false {
        didSet {
            SessionStore.shared.updateConnectionStatus(for: server.id, connected: isConnected)
        }
    }
    var showReconnectPrompt: Bool = false
    private(set) var connectionReport: ConnectionReport
    private(set) var sessionBadge: SessionBadge?
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var userInitiatedDisconnect = false
    private var appInBackground = false
    private var shouldAutoReconnectOnResume = false
    private var autoResumeReconnectBudget = AutoResumeReconnectBudget()
    private var backgroundDisconnectMessagePending = false
    /// The liveness probe that decides whether a returned-to session is still attached.
    private var connectionCheckTask: Task<Void, Never>?
    private var receivedOutputDuringCheck = false
    /// Without a network a probe can only fail, and its failure closes the connection.
    @ObservationIgnored var isNetworkAvailable: @MainActor () -> Bool = { NetworkMonitor.shared.isConnected }
    @ObservationIgnored var countFeatureUse: @MainActor (TermexTelemetry.Feature) -> Void = { TermexTelemetry.feature($0) }
    /// How a status that goes away by itself waits for its time, in seconds.
    @ObservationIgnored var waitToClearStatus: @MainActor (TimeInterval) async -> Void = { delay in
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }
    @ObservationIgnored var waitToReconnect: @MainActor (TimeInterval) async -> Void = { delay in
        try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
    }
    @ObservationIgnored var manualReconnectPollInterval: Duration = .milliseconds(100)
    /// Set when the idle policy closes the session, so the close that follows is
    /// reported as planned rather than as a transport failure and is not retried.
    private var idleDisconnectMessage: String?

    private var session: (any TerminalTransportSession)?
    private var inputContinuation: AsyncStream<PendingInputWrite>.Continuation?
    private var inputWriterTask: Task<Void, Never>?
    private var activeConnectionTransport: ConnectionTransport?
    @ObservationIgnored private var outputTask: Task<Void, Never>?
    @ObservationIgnored private var disconnectTask: Task<Void, Never>?
    @ObservationIgnored private var reconnectTask: Task<Void, Never>?
    @ObservationIgnored private var stallWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var pendingTmuxAttachTask: Task<Void, Never>?
    @ObservationIgnored private var trustPromptMonitorTask: Task<Void, Never>?
    /// Identifies the newest connection attempt. A connection task that ends
    /// late (after a quick disconnect and reconnect) only clears engine state
    /// while its generation is still current.
    @ObservationIgnored private(set) var connectionGeneration: UInt64 = 0
    @ObservationIgnored private var isRefreshingForwardStatus = false
    /// Bumped whenever the forward list is torn down or taken over (disconnect,
    /// tmux failure, end of the shell). A forward start that completes under an older
    /// epoch belongs to no one: it is stopped instead of appended.
    @ObservationIgnored private var forwardEpoch: UInt64 = 0
    /// Forward stops still running; restore waits for them so a fixed port
    /// the old listener holds is free before it binds again.
    @ObservationIgnored private var pendingForwardStops: [UUID: Task<Void, Never>] = [:]
    /// How long restore waits in total for pending forward stops before it
    /// binds anyway; a port still held then is retried when its stop ends.
    @ObservationIgnored var forwardStopWaitLimit: Duration = .seconds(5)
    /// Rows restore left in error; each is retried once when a stop of a
    /// handle on the same port completes (the old listener let go of it).
    @ObservationIgnored private var forwardRetryOnPortRelease: Set<UUID> = []
    /// Rows that are being started again, by hand or after a port was released.
    @ObservationIgnored private var forwardRetriesUnderWay: Set<UUID> = []
    /// Every handle is stopped once, by the first that asks. Others wait for that stop.
    @ObservationIgnored private(set) var stopsByHandle: [UUID: Task<Void, Never>] = [:]
    /// Manual or retried starts still awaiting the transport, with the
    /// generation and epoch they belong to, so restore does not duplicate them.
    @ObservationIgnored private var inFlightForwardStarts: [UUID: (forward: SSHForward, generation: UInt64, epoch: UInt64)] = [:]
    /// Configured forwards the user stopped, by description. They stay stopped
    /// over reconnects, until the user starts them again or disconnects.
    @ObservationIgnored private var userStoppedForwards: Set<String> = []
    /// The connection whose output the terminal received last.
    @ObservationIgnored private var lastFedGeneration: UInt64?
    /// Identifies the passphrase request that owns `passphraseContinuation`.
    @ObservationIgnored private var passphraseRequestID: UUID?
    /// How long an attach may stay without confirmation.
    @ObservationIgnored var persistentTmuxAttachTimeout: Duration = .seconds(20)
    private var cachedProxyHops: [SSHProxyHop] = []
    private var cachedAuth: SSHAuthentication?
    private var cachedHost: SSHHost?
    private var cachedAgentProvider: AgentIdentityProvider?
    /// The timeouts of the connect. Its forwards use them as well.
    private var cachedTimeouts = SSHConnectionTimeouts.default
    private var forwardAgentEnabled = false
    private var keepAliveInterval: TimeInterval?
    private var passphraseContinuation: CheckedContinuation<String?, Never>?
    private var passphraseWaiter: UUID?
    private var reconnectAttempt = 0
    /// The engine, not the user, is bringing a lost session back. Stays set over
    /// failed attempts, so that the next one follows.
    private var isReconnectingAutomatically = false
    /// Set by the first confirmed connection, cleared when the user disconnects.
    /// A first connection that fails is not retried.
    private var hasEstablishedSession = false
    /// Shells in a row that closed before tmux confirmed the attach.
    private var unconfirmedAttachCount = 0
    private static let unconfirmedAttachLimit = 3
    private var lastActivityDate = Date()
    private var pendingReconnectContainer: ModelContainer?
    private var pendingReconnectWithoutPersistentTmux = false
    private var pendingTmuxAttachMode: PendingTmuxAttachMode = .none
    private var pendingTmuxAttachOutputBuffer: [UInt8] = []
    /// The attach script, until the loader on the server asks for it.
    private var pendingTmuxScript: String?
    /// The server ended the session instead of running the loader command. Later connections
    /// type it into the login shell.
    private var serverIgnoresTerminalCommand = false
    /// What the attach script reported when the tmux client of this connection stopped.
    private var tmuxClientEnd: TmuxClientEnd?
    /// The engine closed the login shell that was left after the tmux client stopped.
    private var closedAfterTmuxClientEnd = false
    private var tmuxResumeCoordinator: TmuxResumeCoordinator?
    @ObservationIgnored private var runtimeMarkerFilter = TmuxRuntimeMarkerFilter()
    @ObservationIgnored private var heldOutputTask: Task<Void, Never>?
    /// How long output that may be the start of a marker waits for the rest. It delays the echo of an
    /// underscore, so it has to stay below what a person notices.
    private static let heldOutputDelay = Duration.milliseconds(50)
    /// The same for output that contains the part all markers share. Only a program that prints it on purpose
    /// has to wait this long.
    private static let heldMarkerDelay = Duration.seconds(2)
    private var pendingTmuxStartupCommandFailure = false
    private var didPresentTmuxStartupCommandFailure = false
    private var bypassPersistentTmuxForNextConnect = false
    private var pendingTmuxRecoveryResult: TmuxAttachResult?
    private var hasConfirmedPersistentTmux = false
    /// The kind of session this connection actually established. Set when the
    /// connection is confirmed, cleared when it ends.
    private(set) var establishedSessionKind: EstablishedSessionKind?
    /// Rises when another shell answers here. Only attaching to the same tmux session again keeps it.
    @ObservationIgnored private(set) var shellGeneration: UInt64 = 0
    /// The newest shell runs in tmux, so a later attach can bring it back.
    @ObservationIgnored private var newestShellIsInTmux = false
    /// A user-requested reconnect is waiting for the old stream to close. The
    /// late close must neither re-offer Reconnect nor start its own reconnect.
    private var userReconnectPending = false
    /// Set by the user's "Start New tmux Session" choice; consumed by the next connect.
    private var startNewTmuxForNextConnect = false
    /// A notice that stays on screen briefly instead of going with the next output chunk.
    private var heldNotice: String?
    private var suppressTerminalDeviceAttributesUntil: Date = .distantPast
    var transferConnectionContext: TransferConnectionContext? {
        guard let cachedHost, let cachedAuth else { return nil }
        return TransferConnectionContext(
            host: cachedHost,
            auth: cachedAuth,
            proxyHops: cachedProxyHops,
            forwardAgent: forwardAgentEnabled,
            agentProvider: cachedAgentProvider,
            keepAliveInterval: keepAliveInterval
        )
    }
    /// The preview listeners of the simulated local forwards, by row.
    private var demoForwardListeners: [UUID: any DemoForwardListener] = [:]
    /// Starts that wait until their listener is ready, has failed or is stopped, by row.
    private var demoForwardWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    /// Stopped listeners that may still hold their port, by row.
    private var demoForwardClosings: [UUID: Task<Void, Never>] = [:]
    private let makeDemoForwardListener: DemoForwardListenerFactory
    private let eventStore: SessionEventStore
    private let isDemoModeEnabledProvider: () -> Bool
    private let transport: SSHTransportAdapter
    private let transportRegistry: TerminalTransportRegistry
    private let secureStore: SecureStoreAdapter
    private let trustProgress: KnownHostsTrustProgressAdapter
    private let hasSavedTmuxSession: (UUID) -> Bool
    private let localSessionFactory: @Sendable (String) -> any TerminalTransportSession
    /// Builds what tmux starts with from the commands that can run. The last value says whether the terminal is UTF-8.
    private let makeTmuxSessionConfig: (ServerProfile, [String], Bool) -> TmuxSessionConfig
    /// Passwords typed after a refused login, each for the one server that refused it. They serve
    /// the reconnects of this session too, until the user disconnects or the server refuses them.
    private var typedPasswords = TypedPasswords()
    /// Where the typed password of the destination belongs. An edited server or another SSH config
    /// can lead elsewhere at the next reconnect.
    private var typedPasswordLogin: JumpHostLogin?
    /// The jump host that needs the next typed password, or nil for the destination.
    private var passwordRequester: JumpHostLogin?
    /// Set by the switch below the password field.
    var savesTypedPassword = false
    /// A typed password that goes to the Keychain once the server has accepted it.
    private var passwordToSave: PasswordToSave?

    /// The typed password, with what was saved for the server when it was typed.
    private struct PasswordToSave {
        let password: String
        let savedID: String?
        let saved: SecretLookup<Data>
    }

    enum EnvironmentalStatus {
        case good, moderate, poor
    }

    private enum PendingTmuxAttachMode {
        case none
        case initial
        case resumed
    }

    struct AutoResumeReconnectBudget {
        static let defaultAttempts = 3
        private(set) var remainingAttempts = 0

        var isArmed: Bool {
            remainingAttempts > 0
        }

        mutating func arm(maxAttempts: Int = defaultAttempts) {
            remainingAttempts = max(0, maxAttempts)
        }

        mutating func consume() -> Bool {
            guard remainingAttempts > 0 else { return false }
            remainingAttempts -= 1
            return true
        }

        mutating func clear() {
            remainingAttempts = 0
        }
    }

    var environmentalStatus: EnvironmentalStatus {
        let thermal = ProcessInfo.processInfo.thermalState
        let net = NetworkMonitor.shared.isExpensive

        if thermal == .critical || !NetworkMonitor.shared.isConnected {
            return .poor
        }
        if thermal == .serious || net {
            return .moderate
        }
        return .good
    }

    init(
        server: ServerProfile,
        isDemoModeEnabled: @escaping () -> Bool = { AppModeManager.isDemoModeEnabled() },
        transport: SSHTransportAdapter = .live,
        transportRegistry: TerminalTransportRegistry? = nil,
        secureStore: SecureStoreAdapter = .live,
        trustProgress: KnownHostsTrustProgressAdapter = .live,
        hasSavedTmuxSession: @escaping (UUID) -> Bool = { serverID in
            SessionResumeStore.load()?.serverIDs.contains(serverID) == true
        },
        localSessionFactory: @escaping @Sendable (String) -> any TerminalTransportSession = { username in
            LocalTerminalTransportSession(username: username)
        },
        makeTmuxSessionConfig: @escaping (ServerProfile, [String], Bool) -> TmuxSessionConfig = {
            $0.tmuxSessionConfig(startupCommands: $1, terminalIsUTF8: $2)
        },
        makeDemoForwardListener: @escaping DemoForwardListenerFactory = { port, onEvent in
            DemoForwardServer(port: port, onEvent: onEvent)
        },
        eventStore: SessionEventStore = .shared
    ) {
        self.server = server
        self.isDemoModeEnabledProvider = isDemoModeEnabled
        self.transport = transport
        self.transportRegistry = transportRegistry ?? TerminalTransportRegistry(sshTransport: transport)
        self.secureStore = secureStore
        self.trustProgress = trustProgress
        self.hasSavedTmuxSession = hasSavedTmuxSession
        self.localSessionFactory = localSessionFactory
        self.makeTmuxSessionConfig = makeTmuxSessionConfig
        self.makeDemoForwardListener = makeDemoForwardListener
        self.eventStore = eventStore
        self.connectionReport = ConnectionReport(serverName: server.displayName)
    }
    
    deinit {
        outputTask?.cancel()
        disconnectTask?.cancel()
        reconnectTask?.cancel()
        stallWatchdogTask?.cancel()
        pendingTmuxAttachTask?.cancel()
        trustPromptMonitorTask?.cancel()
        // Final release of the display link and renderer if the session is dropped without a store removal.
        let controller = terminalController
        Task { @MainActor in controller.dispose() }
    }

    var title: String {
        server.displayName
    }

    var canResumePersistentTmux: Bool {
        server.usePersistentTmux && establishedSessionKind == .persistentTmux
    }

    /// A plain shell on a server that normally uses tmux: the user connected without it.
    private var hasBypassedPersistentTmux: Bool {
        server.usePersistentTmux && establishedSessionKind == .plainShell
    }

    var isDemoSession: Bool {
        isDemoModeEnabled
    }

    var pendingTmuxFailure: TmuxAttachResult? {
        pendingTmuxRecoveryResult
    }

    var canRetryWithoutTmux: Bool {
        switch pendingTmuxRecoveryResult {
        case .tmuxMissing, .tmuxTooOld, .attachFailed, .workingDirectoryMissing:
            return true
        case .attached, .created, .sessionGone, .startupCommandFailed, nil:
            return false
        }
    }

    /// The saved tmux session is gone; the user can explicitly start a fresh one.
    var canStartNewTmuxSession: Bool {
        pendingTmuxRecoveryResult == .sessionGone
    }

    // MARK: - Connection

    func start(using modelContext: ModelContext) {
        connect(using: modelContext)
    }

    /// Retry connection with a user-supplied password (auth failure auto-fix)
    func connectWithPassword(_ password: String, using modelContext: ModelContext) {
        typedPasswords.set(password, for: passwordRequester)
        if passwordRequester == nil { typedPasswordLogin = destinationLogin }
        passwordToSave = savesTypedPassword && canSaveTypedPassword
            ? PasswordToSave(
                password: password,
                savedID: server.passwordKeychainID,
                saved: secureStore.lookUp(server.passwordKeychainID)
            )
            : nil
        savesTypedPassword = false
        connect(using: modelContext)
    }

    private var destinationLogin: JumpHostLogin {
        let snapshot = ServerSnapshot(server: server)
        let config = (try? resolveConfig(for: snapshot)) ?? nil
        return JumpHostLogin(resolvedEndpoint(of: snapshot, config: config))
    }

    /// False for a jump host, whose login is not that of this server, for a server that is not
    /// saved, and for one that logs in with keys only and would never use a saved password.
    var canSaveTypedPassword: Bool {
        passwordRequester == nil && server.modelContext != nil && server.authMode != .key
    }

    /// Whether another password was saved, or the saved one removed, since `accepted` was typed. A saved
    /// password that cannot be read does not count: saving then says why it fails.
    private func savedPasswordChanged(since accepted: PasswordToSave) -> Bool {
        guard accepted.savedID == server.passwordKeychainID else { return true }
        switch (accepted.saved, secureStore.lookUp(server.passwordKeychainID)) {
        case (.found(let old), .found(let new)): return old != new
        case (.found, .missing), (.missing, .found): return true
        default: return false
        }
    }

    private func saveAcceptedPassword() {
        guard let accepted = passwordToSave else { return }
        passwordToSave = nil
        // The server was edited while this connection was being made.
        guard typedPasswordLogin == destinationLogin, canSaveTypedPassword,
              !savedPasswordChanged(since: accepted) else { return }
        let password = accepted.password
        let previousID = server.passwordKeychainID
        do {
            try CredentialRepair.savePassword(password, for: server, secureStore: secureStore)
            // With an earlier password the link is saved already.
            if previousID == nil { try server.modelContext?.save() }
        } catch {
            if previousID == nil, let id = server.passwordKeychainID {
                server.passwordKeychainID = nil
                secureStore.delete(id)
            }
            errorMessage = "The connection is open, but the password could not be saved. \(error.localizedDescription)"
        }
    }

    func connect(using modelContext: ModelContext) {
        guard outputTask == nil else { return }
        guard !isConnected else { return }

        if isDemoModeEnabled {
            startDemoSession()
            return
        }

        // A sample left behind by Demo Mode must never become a live target
        // (including via a restored route) until its host has been edited.
        if server.connectionTransport != .local, DemoSamples.blocksLiveConnection(server) {
            errorMessage = DemoSamples.liveConnectionBlockedMessage
            lifecycleState = .failed
            return
        }

        if server.connectionTransport == .local {
            startLocalSession()
            return
        }

        userInitiatedDisconnect = false
        idleDisconnectMessage = nil
        connectionCheckTask?.cancel()
        connectionCheckTask = nil
        // What the last attempt found out about the route and the keys says nothing about this one,
        // which can fail before it has a report of its own.
        connectionReport = ConnectionReport(serverName: server.displayName)
        let reconnectingFromResume = shouldAutoReconnectOnResume || isReconnectingAutomatically
        shouldAutoReconnectOnResume = false
        // An earlier launch may have confirmed the session.
        if hasSavedTmuxSession(server.id) {
            hasConfirmedPersistentTmux = true
        }
        backgroundDisconnectMessagePending = false
        showReconnectPrompt = false
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        connectionError = nil
        errorMessage = nil
        forwardError = nil
        sessionBadge = nil
        lifecycleState = reconnectAttempt > 0 ? .reconnecting : .connecting
        clearPendingTmuxAttach()
        tmuxClientEnd = nil
        closedAfterTmuxClientEnd = false
        pendingTmuxStartupCommandFailure = false
        didPresentTmuxStartupCommandFailure = false
        pendingTmuxRecoveryResult = nil
        establishedSessionKind = nil
        userReconnectPending = false
        heldNotice = nil
        trustPromptMonitorTask?.cancel()
        trustPromptMonitorTask = nil
        reconnectTask?.cancel()
        stallWatchdogTask?.cancel()
        tearDownInputWriter()
        let generation = beginConnectionGeneration()
        if self.typedPasswords.destination?.isEmpty == false, typedPasswordLogin != destinationLogin {
            self.typedPasswords.set("", for: nil)
            passwordToSave = nil
        }
        let typedPasswords = self.typedPasswords
        passwordRequester = nil
        Log.sessionDebug(
            "terminal connect start server id=\(server.id.uuidString) reconnectAttempt=\(reconnectAttempt)",
            serverID: server.id
        )
        setConnectionPhase(
            reconnectAttempt > 0 ? .reconnecting : .resolvingConfig,
            status: reconnectAttempt > 0 ? "Reconnecting (attempt \(reconnectAttempt))" : ConnectionPhase.resolvingConfig.statusText
        )
        recordEvent(
            kind: "connect.start",
            message: reconnectAttempt > 0
                ? "Reconnecting to \(server.displayName)."
                : "Connecting to \(server.displayName)."
        )
        let serverSnapshot = ServerSnapshot(server: server)
        let container = modelContext.container
        let settings = AppSettings.shared
        let interval = settings.keepAliveEnabled ? TimeInterval(settings.keepAliveInterval) : nil
        let runtimeDefaults = settings.runtimeDefaults
        let timeouts = SSHConnectionTimeouts(
            transportConnect: max(1, TimeInterval(settings.connectionTimeout)),
            interactiveHandshake: max(SSHConnectionTimeouts.default.interactiveHandshake, TimeInterval(settings.connectionTimeout)),
            shellChannelOpen: SSHConnectionTimeouts.default.shellChannelOpen
        )
        outputTask = Task(priority: .userInitiated) { [serverSnapshot, container, interval, runtimeDefaults, timeouts, typedPasswords, reconnectingFromResume, generation, weak self] in
            guard let self else { return }
            var forwardRestoreTask: Task<Void, Never>?
            defer {
                forwardRestoreTask?.cancel()
                Task { @MainActor in
                    // A newer attempt owns the session, input writer, tmux
                    // resume and background task now; leave them alone.
                    guard self.connectionGeneration == generation else { return }
                    self.clearPendingTmuxAttach()
                    self.trustPromptMonitorTask?.cancel()
                    self.trustPromptMonitorTask = nil
                    self.outputTask = nil
                    self.session = nil
                    self.tearDownInputWriter()
                    self.activeConnectionTransport = nil
                    self.establishedSessionKind = nil
                    self.isConnected = false
                    self.stopStallWatchdog()
                    self.endBackgroundTask()
                    self.resumePendingReconnectIfNeeded()
                }
            }

            let context = ModelContext(container)
            context.autosaveEnabled = false
            
            let keyResolver = KeyMaterialResolver(secureStore: self.secureStore) { prompt in
                await self.requestPassphrase(for: prompt, generation: generation)
            }

            do {
                await MainActor.run {
                    if self.reconnectAttempt == 0 {
                        self.setConnectionPhase(.resolvingConfig)
                    }
                }
                let runtimeSettings = TerminalRuntimeSettingsResolver.resolve(
                    server: serverSnapshot,
                    settings: runtimeDefaults,
                    keepAliveInterval: interval
                )
                var connectionPlan = try await ConnectionResolver.resolve(
                    snapshot: serverSnapshot,
                    context: context,
                    keyResolver: keyResolver,
                    secureStore: self.secureStore,
                    passwordOverride: typedPasswords.destination,
                    jumpHostPasswords: typedPasswords.jumpHosts,
                    keepAliveInterval: interval,
                    agentForwardingDefault: runtimeSettings.agentForwarding
                )
                connectionPlan.host.terminal = runtimeSettings.terminalType
                connectionPlan.host.sshfpCheck = runtimeSettings.sshfpCheck
                if !connectionPlan.unlockFailures.isEmpty {
                    await MainActor.run {
                        for failure in connectionPlan.unlockFailures {
                            KeyUnlockCache.shared.clear(id: failure.keychainID)
                        }
                    }
                }
                let config = connectionPlan.config
                let auth = connectionPlan.auth
                let proxyHops = connectionPlan.proxyHops
                let host = connectionPlan.host
                try await MainActor.run {
                    // A cancelled attempt must not name its account in Recent Events.
                    try Task.checkCancellation()
                    self.recordEvent(
                        kind: "auth.ready",
                        message: "Credentials ready for \(host.username)@\(host.hostname):\(host.port)."
                    )
                }

                try Task.checkCancellation()
                await MainActor.run {
                    self.cachedHost = host
                    self.cachedAuth = auth
                    self.cachedProxyHops = proxyHops
                    self.cachedAgentProvider = connectionPlan.agentProvider
                    self.cachedTimeouts = timeouts
                    self.forwardAgentEnabled = connectionPlan.forwardAgent
                    self.keepAliveInterval = connectionPlan.keepAliveInterval
                    self.connectionReport = connectionPlan.report
                    let skippedKeys = connectionPlan.readFailures.map(\.message)
                    self.connectionReport.skippedKeys = skippedKeys.isEmpty ? nil : skippedKeys
                    for message in skippedKeys {
                        self.recordEvent(kind: "auth.key.skipped", message: message)
                    }
                }

                await LocalNetworkPermissionTrigger.requestIfNeeded(
                    for: ([host.hostname] + proxyHops.map(\.host.hostname))
                )
                let termSize = await MainActor.run { self.terminalController.terminalSize }
                let shouldUsePersistentTmux = self.server.usePersistentTmux && !self.bypassPersistentTmuxForNextConnect
                let tmuxConfig = shouldUsePersistentTmux
                    ? self.makeTmuxSessionConfig(
                        self.server, self.runnableStartupCommands, runtimeSettings.textEncoding == .utf8
                    )
                    : nil
                let tmuxLoader = shouldUsePersistentTmux && !self.serverIgnoresTerminalCommand
                    ? TmuxSessionPlan.loaderCommand
                    : nil
                try Task.checkCancellation()
                await MainActor.run {
                    self.startTrustPromptMonitor(for: [host] + proxyHops.map(\.host))
                }
                let transportDriver = await MainActor.run {
                    self.transportRegistry.transport(for: self.server)
                }
                var transportContext = TerminalTransportContext(
                    server: serverSnapshot,
                    connectionPlan: connectionPlan,
                    terminalSize: TerminalTransportSize(
                        columns: termSize?.columns ?? 80,
                        rows: termSize?.rows ?? 24
                    ),
                    timeouts: timeouts,
                    runtimeSettings: runtimeSettings,
                    command: tmuxLoader
                )
                // A banner can hold what the login still needs, such as a link to approve it.
                transportContext.loginBanner = { [weak self] banner in
                    Task { @MainActor [weak self] in
                        guard let self, self.connectionGeneration == generation, !self.isConnected,
                              self.session == nil else { return }
                        self.setConnectionPhase(.authenticating, status: "Message from \(banner.hostname): \(banner.text)")
                    }
                }
                let terminalSession = try await transportDriver.open(
                    context: transportContext,
                    progress: { [weak self] progress in
                        Task { @MainActor [weak self] in
                            guard let self, self.connectionGeneration == generation else { return }
                            self.handleSSHProgress(progress)
                        }
                    }
                )
                if Task.isCancelled || self.connectionGeneration != generation {
                    await terminalSession.close()
                    throw CancellationError()
                }
                await MainActor.run {
                    Log.sessionDebug(
                        "terminal connect transport succeeded server id=\(self.server.id.uuidString)",
                        serverID: self.server.id
                    )
                    self.recordEvent(
                        kind: "auth.success",
                        message: "Authenticated to \(host.username)@\(host.hostname):\(host.port)."
                    )
                    self.stopTrustPromptMonitor()
                    self.pendingTmuxAttachTask?.cancel()
                    self.session = terminalSession
                    self.saveAcceptedPassword()
                    // The surface may have resized before or during connection; the remote only
                    // knows the size the channel opened with. Send the latest grid now.
                    if let grid = self.terminalController.terminalSize {
                        self.resize(grid.columns, grid.rows)
                    }
                    self.activeConnectionTransport = transportDriver.kind
                    self.recordActivity()
                    if let banner = terminalSession.bannerMessage, !banner.isEmpty {
                        self.feedTerminal(terminalOutput(forBanner: banner))
                    }
                    self.startStallWatchdog()
                    if let tmuxConfig {
                        // A session the app already attached to must never be replaced silently,
                        // and one it never attached to cannot have ended. How this connection
                        // was started, by hand or by resume, says nothing about either.
                        let intent: TmuxAttachIntent
                        if self.startNewTmuxForNextConnect {
                            intent = .startNew
                        } else if self.hasConfirmedPersistentTmux {
                            intent = .restore
                        } else {
                            intent = .initial
                        }
                        self.lifecycleState = .checkingTmux
                        self.setConnectionPhase(
                            .checkingTmux,
                            status: intent == .restore ? "Checking tmux session" : "Checking tmux"
                        )
                        self.beginPendingTmuxAttach(resumedConnection: intent == .restore)
                        self.startNewTmuxForNextConnect = false
                        self.pendingTmuxScript = TmuxSessionPlan.attachCommand(for: tmuxConfig, intent: intent)
                        if tmuxLoader == nil || terminalSession.needsTypedCommand {
                            self.recordEvent(
                                kind: "tmux.attach.typed",
                                message: "The server runs no commands on a terminal. Typing the tmux start command into the login shell."
                            )
                            self.transmit(Array(TmuxSessionPlan.loaderInput.utf8)[...])
                        }
                    } else {
                        self.bypassPersistentTmuxForNextConnect = false
                        self.startNewTmuxForNextConnect = false
                        self.finishTransportConnection(
                            resumedConnection: reconnectingFromResume && self.hasEstablishedSession,
                            kind: .plainShell
                        )
                        if let startup = self.startupTyping {
                            self.send(Array(startup.utf8)[...])
                        }
                        self.reportSkippedStartupSnippets()
                    }
                    }

                // Capture the forward epoch now: a tmux failure that runs before
                // the queued restore starts must not hand restore its new epoch.
                let restoreEpoch = self.forwardEpoch
                forwardRestoreTask = Task { [weak self] in
                    guard let self else { return }
                    await self.restoreForwards(
                        using: config,
                        server: serverSnapshot,
                        isRecovery: reconnectingFromResume,
                        generation: generation,
                        epoch: restoreEpoch
                    )
                }

                for await received in terminalSession.output {
                    if Task.isCancelled { break }
                    let chunk = terminalSession.textEncoding == .isoLatin1
                        ? TerminalLatin1.utf8(from: received)
                        : received

                    await MainActor.run {
                        // The status line of tmux changes every minute, so output says nothing
                        // about the user there. In a plain shell it can be a running job.
                        if self.establishedSessionKind != .persistentTmux {
                            self.recordActivity()
                        }
                        self.noteOutputAfterReturn()
                        if self.connectionPhase == .checkingConnection, !self.appInBackground, !chunk.isEmpty {
                            self.confirmConnection(evidence: "The remote side sent output.")
                        }
                        let attachResolvedChunk = self.resolvePendingTmuxAttachIfNeeded(from: chunk)
                        let displayChunk = self.consumeRuntimeTmuxMarkersIfNeeded(from: attachResolvedChunk)
                        self.feedTerminal(displayChunk)
                        if self.statusText != nil, self.pendingTmuxAttachMode == .none, self.heldNotice == nil,
                           self.pendingTmuxRecoveryResult == nil {
                            self.statusText = nil
                        }
                    }
                }

                // Output stream ended — if this wasn't user-initiated, show reconnect option
                if !Task.isCancelled {
                    await MainActor.run {
                        guard self.connectionGeneration == generation else { return }
                        self.feedTerminal(self.takeHeldOutput())
                        self.terminalController.finishOutput()
                        self.stopStallWatchdog()
                        self.noteTelemetryEnded()
                        self.connectionCheckTask?.cancel()
                        self.connectionCheckTask = nil
                        if !self.userInitiatedDisconnect {
                            if self.pendingTmuxAttachMode != .none, !self.appInBackground {
                                self.noteShellClosedBeforeTmuxAttach()
                            }
                            if self.pendingTmuxScript != nil, tmuxLoader != nil, case .exited = terminalSession.end {
                                self.noteLoaderIgnored()
                            }
                            // The user's own Reconnect and the idle policy have their own outcome.
                            let endMessage = self.userReconnectPending || self.idleDisconnectMessage != nil
                                ? nil
                                : self.normalEndMessage(of: terminalSession)
                            if endMessage != nil {
                                self.pendingReconnectContainer = nil
                                self.pendingReconnectWithoutPersistentTmux = false
                                self.autoResumeReconnectBudget.clear()
                            }
                            let bypassedPersistentTmux = self.hasBypassedPersistentTmux
                            self.clearPendingTmuxAttach()
                            self.establishedSessionKind = nil
                            self.isConnected = false
                            let hasQueuedReconnect = self.pendingReconnectContainer != nil
                            // Only the user can go on from there, so it shows also after a return to the app.
                            let attachFailed = self.pendingTmuxRecoveryResult != nil
                            // The user already pressed Reconnect and it is waiting for this close.
                            let userRetryPending = self.userReconnectPending
                            let shouldAttemptAutoResume = (self.appInBackground || hasQueuedReconnect)
                                && self.autoResumeReconnectBudget.isArmed
                            let plannedIdleMessage = self.idleDisconnectMessage
                            let shouldAttemptPersistentTmuxReconnect = !userRetryPending
                                && plannedIdleMessage == nil
                                && endMessage == nil
                                && shouldAutoReconnectPersistentTmux(
                                    appInBackground: self.appInBackground,
                                    usePersistentTmux: self.server.usePersistentTmux && !bypassedPersistentTmux,
                                    pendingTmuxFailure: self.pendingTmuxRecoveryResult
                                )
                            self.showReconnectPrompt = (!self.appInBackground || attachFailed)
                                && !hasQueuedReconnect
                                && !userRetryPending
                                && !shouldAttemptPersistentTmuxReconnect
                            self.backgroundDisconnectMessagePending = self.appInBackground && !attachFailed
                            self.shouldAutoReconnectOnResume = shouldAttemptAutoResume
                            if shouldAttemptAutoResume, bypassedPersistentTmux {
                                self.bypassPersistentTmuxForNextConnect = true
                            }
                            // A tmux failure (timeout, tmux missing, session gone) keeps its
                            // reason and its recovery choices through the close, until the
                            // user retries or disconnects.
                            if let endMessage {
                                self.recordEvent(kind: "session.ended", message: endMessage)
                            } else {
                                self.recordEvent(
                                    kind: "network.lost",
                                    message: self.appInBackground && !attachFailed
                                        ? "Connection paused while the app was in the background."
                                        : "Connection closed unexpectedly."
                                )
                            }
                            self.markActiveForwardsInactive(reason: "connection closed")
                            if let plannedIdleMessage {
                                // Planned: the idle policy closed it. Keep its explanation.
                                self.lifecycleState = .idle
                                self.connectionPhase = .idle
                                self.sessionBadge = .paused
                                self.statusText = plannedIdleMessage
                                self.connectionReport.lastStatus = plannedIdleMessage
                                self.connectionReport.lastError = nil
                                self.showReconnectPrompt = true
                            } else if let endMessage {
                                self.backgroundDisconnectMessagePending = false
                                self.lifecycleState = .idle
                                self.setConnectionPhase(.idle, status: endMessage)
                                self.sessionBadge = nil
                                self.showReconnectPrompt = true
                            } else if self.appInBackground, !attachFailed {
                                self.lifecycleState = .suspended
                                self.setConnectionPhase(.suspended)
                                self.sessionBadge = .paused
                                self.connectionReport.lastStatus = "Paused in background"
                            } else if !attachFailed, !hasQueuedReconnect, !userRetryPending,
                                      !shouldAttemptPersistentTmuxReconnect {
                                // An interrupted connection says so instead of going quiet.
                                self.lifecycleState = .failed
                                self.connectionPhase = .failed
                                self.sessionBadge = .error
                                self.statusText = "Connection interrupted."
                                self.connectionReport.lastStatus = "Connection interrupted"
                                self.connectionReport.lastError = "The connection closed unexpectedly."
                            }
                            if shouldAttemptPersistentTmuxReconnect {
                                self.outputTask = nil
                                self.lifecycleState = .reconnecting
                                self.setConnectionPhase(.reconnecting, status: "Connection ended. Reconnecting to persistent tmux session")
                                self.scheduleReconnect(using: modelContext, status: "Reconnecting", allowActiveOutputTask: true)
                            }
                        }
                    }
                }
            } catch is CancellationError {
                return
            } catch let sshError as NIOSSHError {
                await MainActor.run {
                    // A cancelled or superseded attempt must not mark a newer session failed.
                    guard !Task.isCancelled, self.connectionGeneration == generation else { return }
                    Log.sessionDebug(
                        "terminal connect failed ssh server id=\(self.server.id.uuidString) error=\(sshError.localizedDescription)",
                        serverID: self.server.id
                    )
                    self.handleConnectionFailure(sshError, using: modelContext)
                }
            } catch {
                await MainActor.run {
                    guard !Task.isCancelled, self.connectionGeneration == generation else { return }
                    Log.sessionDebug(
                        "terminal connect failed server id=\(self.server.id.uuidString) error=\(error.localizedDescription)",
                        serverID: self.server.id
                    )
                    self.handleConnectionFailure(error, using: modelContext)
                }
            }
        }
    }

    func disconnect() {
        noteTelemetryEnded()
        userInitiatedDisconnect = true
        shouldAutoReconnectOnResume = false
        autoResumeReconnectBudget.clear()
        backgroundDisconnectMessagePending = false
        isConnected = false
        lifecycleState = .idle
        connectionPhase = .idle
        statusText = nil
        showReconnectPrompt = false
        sessionBadge = nil
        clearPendingTmuxAttach()
        trustPromptMonitorTask?.cancel()
        trustPromptMonitorTask = nil
        pendingTmuxStartupCommandFailure = false
        didPresentTmuxStartupCommandFailure = false
        bypassPersistentTmuxForNextConnect = false
        startNewTmuxForNextConnect = false
        pendingTmuxRecoveryResult = nil
        establishedSessionKind = nil
        userReconnectPending = false
        heldNotice = nil
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        connectionReport.lastStatus = "Disconnected"
        connectionError = nil
        errorMessage = nil
        recordEvent(kind: "disconnect.manual", message: "Disconnected by user.")
        endBackgroundTask()
        let wasLocalSession = activeConnectionTransport == .local
        // A new generation fences off everything the old attempt still has in
        // flight: progress, cleanup, forward restore and reconnect tasks.
        _ = beginConnectionGeneration()
        cancelPassphrase()
        tearDownInputWriter()
        reconnectTask?.cancel()
        connectionCheckTask?.cancel()
        connectionCheckTask = nil
        idleDisconnectMessage = nil
        reconnectAttempt = 0
        isReconnectingAutomatically = false
        hasEstablishedSession = false
        unconfirmedAttachCount = 0
        userStoppedForwards.removeAll()
        stallWatchdogTask?.cancel()
        outputTask?.cancel()
        outputTask = nil
        let currentSession = session
        session = nil
        activeConnectionTransport = nil
        
        if isDemoModeEnabled {
            detachAllForwards()
            Task {
                await currentSession?.close()
            }
            clearCachedAuthMaterial()
            return
        }
        if wasLocalSession {
            Task {
                await currentSession?.close()
            }
            clearCachedAuthMaterial()
            return
        }

        // Detach the forwards and drop the credentials now: a quick reconnect
        // may restore forwards and cache its own credentials before this
        // teardown finishes closing the old session.
        // The forward stops start now rather than behind the shell close, so a
        // quick reconnect's restore (which waits for them) can rebind the port.
        let forwardStops = detachAllForwards()
        clearCachedAuthMaterial()
        disconnectTask?.cancel()
        disconnectTask = Task {
            if let currentSession {
                await currentSession.close()
            }
            await forwardStops?.value
            // Release only the pool lease this tab's own shell took; a tab
            // with no current shell releases nothing.
            if let ssh = currentSession as? SSHTerminalTransportSession {
                await self.transport.disconnect(ssh.shell)
            }
        }
    }

    /// Zeroes all cached authentication material from memory.
    private func clearCachedAuthMaterial() {
        cachedAuth = nil
        cachedHost = nil
        cachedProxyHops = []
        cachedAgentProvider = nil
        // Not `passwordRequester`: an error sheet that is still open must point at the right server.
        typedPasswords = TypedPasswords()
        passwordToSave = nil
        savesTypedPassword = false
    }

    /// Everything that waits for tmux to confirm the attach.
    private func clearPendingTmuxAttach() {
        pendingTmuxAttachTask?.cancel()
        pendingTmuxAttachTask = nil
        pendingTmuxAttachMode = .none
        pendingTmuxAttachOutputBuffer = []
        pendingTmuxScript = nil
        tmuxResumeCoordinator = nil
    }

    /// Forgets the reconnect that a return to the app or to the network has queued.
    private func clearQueuedReconnect() {
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        shouldAutoReconnectOnResume = false
        autoResumeReconnectBudget.clear()
        backgroundDisconnectMessagePending = false
    }

    private func setConnectionPhase(_ phase: ConnectionPhase, status: String? = nil) {
        connectionPhase = phase
        let resolvedStatus = status ?? phase.statusText
        statusText = resolvedStatus
        if let resolvedStatus {
            connectionReport.lastStatus = resolvedStatus
        }
        if phase != .failed {
            connectionReport.lastError = nil
        }
    }

    private func handleSSHProgress(_ progress: SSHConnectionProgress) {
        switch progress {
        case .connectingTransport:
            lifecycleState = reconnectAttempt > 0 ? .reconnecting : .connecting
            if reconnectAttempt > 0 {
                setConnectionPhase(.reconnecting, status: "Reconnecting (attempt \(reconnectAttempt))")
            } else {
                setConnectionPhase(.connectingTransport)
            }
        case .authenticating:
            lifecycleState = .authenticating
            if connectionPhase != .awaitingTrust {
                setConnectionPhase(.authenticating)
            }
        case .openingShell:
            lifecycleState = reconnectAttempt > 0 ? .reconnecting : .connecting
            setConnectionPhase(.openingShell)
        }
    }

    /// Follows only the trust questions for this attempt's own hosts, jump hosts included, and makes
    /// them appear in the window that shows this server.
    private func startTrustPromptMonitor(for hosts: [SSHHost]) {
        let endpoints = Set(hosts.map { KnownHostEndpointKey(hostname: $0.hostname, port: $0.port) })
        let serverID = server.id
        trustPromptMonitorTask?.cancel()
        // Noted before the connection starts, so that no question can come first.
        let attempt = KnownHostsPromptCoordinator.shared.connectionAttemptStarted(to: endpoints) {
            SessionStore.shared.sceneSessionIdentifier(presenting: serverID)
        }
        trustPromptMonitorTask = Task { @MainActor [weak self] in
            defer { KnownHostsPromptCoordinator.shared.connectionAttemptEnded(attempt) }
            guard let self else { return }
            var sawPrompt = false
            for await snapshot in self.trustProgress.snapshots() {
                guard !Task.isCancelled, self.outputTask != nil, !self.isConnected else {
                    break
                }
                if snapshot.isWaiting(for: endpoints) {
                    sawPrompt = true
                    self.setConnectionPhase(.awaitingTrust)
                } else if sawPrompt, self.connectionPhase == .awaitingTrust {
                    self.setConnectionPhase(.authenticating)
                }
            }
        }
    }

    private func stopTrustPromptMonitor() {
        trustPromptMonitorTask?.cancel()
        trustPromptMonitorTask = nil
    }

    @ObservationIgnored private var telemetryConnectedAt: Date?

    /// Counts a successful SSH connection once per connection, and the tmux feature when it is in use.
    private func noteTelemetryConnected() {
        guard !isDemoModeEnabledProvider(), telemetryConnectedAt == nil,
              establishedSessionKind == .persistentTmux || establishedSessionKind == .plainShell else { return }
        telemetryConnectedAt = Date()
        TermexTelemetry.connection(ok: true)
        // Not the server's setting: the user can connect without tmux while it stays on.
        if establishedSessionKind == .persistentTmux { countFeatureUse(.tmux) }
    }

    /// Reports the length of a session that was connected.
    private func noteTelemetryEnded() {
        guard let start = telemetryConnectedAt else { return }
        telemetryConnectedAt = nil
        TermexTelemetry.session(lasted: Date().timeIntervalSince(start))
    }

    private func handleConnectionFailure(_ error: Error, using modelContext: ModelContext) {
        if !isDemoModeEnabledProvider() {
            if telemetryConnectedAt == nil { TermexTelemetry.connection(ok: false) }
            TermexTelemetry.connectionError()
        }
        noteTelemetryEnded()
        let diagnostic = SSHDiagnostic.from(error)
        passwordRequester = (error as? JumpHostCredentialsError)?.login
            ?? (error as? SSHConnectionFailure)?.jumpHost.map {
                JumpHostLogin(hostname: $0.hostname, port: $0.port, username: $0.username)
            }
        if case .authenticationFailed? = SSHCoreError.reason(of: error) {
            // An empty one counts as none, so that a saved password gets its turn again.
            typedPasswords.set("", for: passwordRequester)
            if passwordRequester == nil { passwordToSave = nil }
        }
        if !keepsQueuedReconnect(after: error) { clearQueuedReconnect() }
        // A host-key question that ran into the timeout is still the user's to answer.
        let retriesAutomatically = isReconnectingAutomatically
            && hasEstablishedSession
            && connectionPhase != .awaitingTrust
            && isTransientConnectionFailure(error)
        isReconnectingAutomatically = retriesAutomatically
        stopStallWatchdog()
        stopTrustPromptMonitor()
        // Opens the error sheet, so it stays empty while the engine goes on by itself.
        connectionError = retriesAutomatically ? nil : error
        errorMessage = nil
        clearPendingTmuxAttach()
        lifecycleState = .failed
        setConnectionPhase(.failed, status: diagnostic.summary)
        pendingTmuxRecoveryResult = nil
        establishedSessionKind = nil
        sessionBadge = retriesAutomatically ? .paused : .error
        showReconnectPrompt = !retriesAutomatically && !(appInBackground && shouldAutoReconnectOnResume)
        connectionReport.lastStatus = "Failed"
        connectionReport.lastError = reconnectAttempt > 0
            ? "\(diagnostic.summary) (after \(reconnectAttempt) reconnect attempt\(reconnectAttempt == 1 ? "" : "s"))"
            : diagnostic.summary
        recordEvent(kind: "connect.failed", message: connectionReport.lastError ?? diagnostic.summary)
        markActiveForwardsInactive(reason: "connection failed")
        guard retriesAutomatically else { return }
        if appInBackground {
            deferReconnectToForeground()
        } else {
            scheduleReconnect(using: modelContext, status: "Reconnecting", allowActiveOutputTask: true)
            connectionReport.lastError = diagnostic.summary
        }
    }

    /// Leaving the app during an attempt queues another one. After an answer that only the user can
    /// change it would ask the same question again, or send a refused password a second time.
    private func keepsQueuedReconnect(after error: Error) -> Bool {
        if isTransientConnectionFailure(error) { return true }
        // In the background a password or key can be missing only because the device is locked.
        return appInBackground && (error is AuthResolutionError || error is JumpHostCredentialsError
            || error is ConnectionStoreReadError)
    }

    // MARK: - I/O

    /// Takes the screen and input modes back from whatever program the last session
    /// left running: the alternate screen, kitty keyboard flags, mouse, focus and paste
    /// reports, cursor keys, margins, colours. History stays. The alternate screen is
    /// entered first, because leaving it is what restores the shell's own cursor.
    private static let newSessionModes: [UInt8] = Array((
        "\u{1B}[?1049h\u{1B}[<99u\u{1B}[?1049l\u{1B}[<99u"
            + "\u{1B}[?1;5;6;66;69;1000;1004;1006;2004;2026l\u{1B}[?7;25h"
            + "\u{1B}[4l\u{1B}[m\u{1B}(B\u{1B}7\u{1B}[r\u{1B}8"
    ).utf8)

    /// Shows output of the current session. The transcript records the modes too, so a
    /// rebuilt view ends in the same state.
    private func feedTerminal(_ bytes: [UInt8]) {
        guard !bytes.isEmpty else { return }
        if let lastFedGeneration, lastFedGeneration != connectionGeneration {
            terminalController.forgetReportedHost()
            terminalController.feed(bytes: Self.newSessionModes[...])
        }
        lastFedGeneration = connectionGeneration
        terminalController.feed(bytes: bytes[...])
    }

    private var startupTyping: String? {
        startupInput(environment: server.environmentVariables, commands: runnableStartupCommands)
    }

    /// Startup runs unattended, so nobody can fill in a snippet's `{{placeholder}}`: such a snippet is
    /// left out rather than sent with its braces. The typed startup command goes out as written.
    private var runnableStartupCommands: [String] {
        server.startupSnippetCommands
            .filter { !SnippetPlaceholders.hasPlaceholders($0) }
            // Takes the backslash from braces that are meant as written.
            .map { SnippetPlaceholders.substitute($0, values: [:]) }
            + [server.startupCommand].compactMap { $0 }
    }

    /// Says which values were missing, so a left-out startup snippet is never silent.
    private func reportSkippedStartupSnippets() {
        var names: [String] = []
        for name in server.startupSnippetCommands.flatMap({ SnippetPlaceholders.names(in: $0) })
        where !names.contains(name) {
            names.append(name)
        }
        guard !names.isEmpty else { return }
        let message = "A startup snippet was not sent because it needs values for: \(names.joined(separator: ", ")). "
            + "Run it from Snippets, or edit the server and enter the finished command as its startup command."
        recordEvent(kind: "startup.snippet.skipped", message: message)
        errorMessage = message
    }

    /// Reports at or before this count no longer describe the shell's folder: a reconnect or a
    /// Return (which may run `cd`) happened after them.
    @ObservationIgnored private var staleRemoteFolderReportCount = 0

    private func invalidateReportedRemoteFolder() {
        staleRemoteFolderReportCount = terminalController.remoteCWDReportCount
    }

    /// Where an upload started now would land, classified for confirmation.
    var uploadDestination: UploadDestination {
        UploadDestination.resolve(
            reportedPath: terminalController.remoteCWD,
            reportCount: terminalController.remoteCWDReportCount,
            staleThroughCount: staleRemoteFolderReportCount,
            otherHost: terminalController.remoteCWDIsFromAnotherHost ? (terminalController.remoteCWDHost ?? "") : nil
        )
    }

    func send(_ data: ArraySlice<UInt8>) {
        guard !data.isEmpty else { return }
        // Until tmux is attached the loader reads the terminal: a key would end up in the script.
        guard pendingTmuxAttachMode == .none else { return }
        if data.contains(where: { $0 == 0x0D || $0 == 0x0A }) {
            invalidateReportedRemoteFolder()
        }
        if establishedSessionKind != .persistentTmux || !isAutomaticTerminalReply(data) {
            recordActivity()
        }
        transmit(data)
    }

    private func transmit(_ data: ArraySlice<UInt8>) {
        guard let session else { return }
        // One FIFO writer keeps keystroke order — independent detached tasks
        // carry no ordering guarantee, so rapid input (or a split paste) could
        // reach the channel out of order, and `try?` swallowed failed writes.
        ensureInputWriter()
        // Keys, pastes, snippets and startup commands all pass here.
        let payload = session.textEncoding == .isoLatin1
            ? Data(TerminalLatin1.bytes(fromUTF8: data))
            : Data(data)
        inputContinuation?.yield(PendingInputWrite(session: session, payload: payload))
    }

    private struct PendingInputWrite: Sendable {
        let session: any TerminalTransportSession
        let payload: Data
    }

    private func ensureInputWriter() {
        guard inputWriterTask == nil else { return }
        let (stream, continuation) = AsyncStream.makeStream(of: PendingInputWrite.self)
        inputContinuation = continuation
        inputWriterTask = Task(priority: .userInitiated) { [weak self] in
            for await write in stream {
                do {
                    try await write.session.send(write.payload)
                } catch {
                    self?.noteInputWriteFailure(error)
                }
            }
        }
    }

    private func noteInputWriteFailure(_ error: Error) {
        Log.sessionDebug("terminal input write failed: \(error)")
    }

    private func tearDownInputWriter() {
        inputContinuation?.finish()
        inputContinuation = nil
        inputWriterTask?.cancel()
        inputWriterTask = nil
    }

    func shouldForwardTerminalInput(_ data: ArraySlice<UInt8>) -> Bool {
        shouldForwardTerminalGeneratedInput(
            now: Date(),
            suppressTerminalDeviceAttributesUntil: suppressTerminalDeviceAttributesUntil,
            data: data
        )
    }

    func resize(_ columns: Int, _ rows: Int) {
        guard columns > 0, rows > 0 else { return }
        guard let pixels = terminalController.pixelSize,
              pixels.width > 0,
              pixels.height > 0 else { return }
        session?.resize(columns: columns, rows: rows, pixelWidth: pixels.width, pixelHeight: pixels.height)
    }

    private func startLocalSession() {
        startLineSession(
            localSessionFactory(server.username.isEmpty ? "local" : server.username),
            kind: .local,
            status: "Connected locally",
            event: "Started local terminal."
        )
    }

    /// Demo mode runs every server against the simulated demo server, so the
    /// terminal, Files, transfers and forwards work without a network.
    private func startDemoSession() {
        cachedHost = SSHHost(
            hostname: server.hostname.isEmpty ? DemoServer.hostname : server.hostname,
            port: server.port,
            username: server.username.isEmpty ? DemoServer.username : server.username
        )
        cachedAuth = SSHAuthentication.none
        // After `exit` the forwards of the ended session are still listed. They must not report into this one.
        detachAllForwards()
        startLineSession(
            DemoServer.makeTerminalSession(),
            kind: .demo,
            status: "Connected to demo server",
            event: "Started demo server session."
        )
        let generation = connectionGeneration
        Task { @MainActor [weak self] in
            await self?.startDemoConfiguredForwards(generation: generation)
        }
    }

    private func startLineSession(
        _ localSession: any TerminalTransportSession,
        kind: EstablishedSessionKind,
        status: String,
        event: String
    ) {
        guard session == nil else { return }
        userInitiatedDisconnect = false
        connectionError = nil
        errorMessage = nil
        forwardError = nil
        showReconnectPrompt = false
        userReconnectPending = false
        isReconnectingAutomatically = false
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        sessionBadge = nil
        lifecycleState = .connected
        connectionPhase = .connected
        statusText = nil
        noteShell(in: kind, isNew: true)
        establishedSessionKind = kind
        isConnected = true
        session = localSession
        activeConnectionTransport = .local
        connectionReport = ConnectionReport(serverName: server.displayName)
        connectionReport.lastStatus = status
        recordEvent(kind: "local.start", message: event)
        let generation = beginConnectionGeneration()
        outputTask = Task { [weak self, localSession, generation] in
            for await chunk in localSession.output {
                guard !Task.isCancelled else { break }
                await MainActor.run {
                    guard let self else { return }
                    self.recordActivity()
                    self.noteOutputAfterReturn()
                    self.feedTerminal(chunk)
                }
            }
            await MainActor.run {
                guard let self, self.connectionGeneration == generation else { return }
                self.terminalController.finishOutput()
                self.outputTask = nil
                if self.activeConnectionTransport == .local {
                    self.connectionCheckTask?.cancel()
                    self.connectionCheckTask = nil
                    self.session = nil
                    self.activeConnectionTransport = nil
                    self.establishedSessionKind = nil
                    self.isConnected = false
                    if self.pendingReconnectContainer == nil, !self.userReconnectPending {
                        // `exit` ends the session for good, and nothing else says how to go on.
                        self.recordEvent(kind: "session.ended", message: "Session ended.")
                        self.lifecycleState = .idle
                        self.setConnectionPhase(.idle, status: "Session ended.")
                        self.sessionBadge = nil
                        self.showReconnectPrompt = true
                    }
                    self.resumePendingReconnectIfNeeded()
                }
            }
        }
    }

    // MARK: - Background Lifecycle

    func applicationDidEnterBackground() {
        appInBackground = true
        if AppSettings.shared.passphraseLifetime == .session {
            KeyUnlockCache.shared.clearAll()
        }
        guard !isDemoModeEnabled, isConnected || outputTask != nil || isReconnectingAutomatically else { return }
        // A failed tmux attach whose shell is still closing has nothing to resume.
        guard isConnected || pendingTmuxRecoveryResult == nil else { return }
        if activeConnectionTransport != .local { beginBackgroundTask() }
        connectionCheckTask?.cancel()
        connectionCheckTask = nil
        shouldAutoReconnectOnResume = true
        autoResumeReconnectBudget.arm()
        lifecycleState = .suspended
        connectionPhase = .suspended
        sessionBadge = .paused
    }

    /// Keeps the app running for a while after each switch away. iOS ends the allowance when it is
    /// used up, so every time needs a request of its own.
    private func beginBackgroundTask() {
        endBackgroundTask()
        backgroundTaskID = UIApplication.shared.beginBackgroundTask(withName: "TermexSSH") {
            self.endBackgroundTask()
        }
    }

    private func endBackgroundTask() {
        guard backgroundTaskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTaskID)
        backgroundTaskID = .invalid
    }

    /// Leaves the reconnect, or the check of a connection made meanwhile, to the next
    /// return: in the background the network and the Keychain can go away at any moment.
    private func deferReconnectToForeground() {
        shouldAutoReconnectOnResume = true
        if !autoResumeReconnectBudget.isArmed { autoResumeReconnectBudget.arm() }
        lifecycleState = .suspended
        setConnectionPhase(.suspended)
        sessionBadge = .paused
    }

    func applicationDidBecomeActive(using modelContext: ModelContext) {
        appInBackground = false
        endBackgroundTask()
        guard !isDemoModeEnabled, !userInitiatedDisconnect else { return }

        if isConnected {
            if connectionPhase == .suspended {
                // The connected flag survived the suspension, but nothing has
                // proved the connection did. Keep the buffer and check first.
                pendingReconnectContainer = modelContext.container
                pendingReconnectWithoutPersistentTmux = false
                backgroundDisconnectMessagePending = false
                beginConnectionCheck(using: modelContext, reason: "The app became active")
                return
            }
            if connectionPhase == .connected {
                statusText = nil
                shouldAutoReconnectOnResume = false
                autoResumeReconnectBudget.clear()
                backgroundDisconnectMessagePending = false
            }
            // Any other phase (a check or an attach in progress) keeps its own state.
            return
        }

        guard shouldAutoReconnectOnResume else { return }
        if outputTask != nil {
            pendingReconnectContainer = modelContext.container
            pendingReconnectWithoutPersistentTmux = false
            // The time in the background does not count: the server could not answer the app then.
            if pendingTmuxAttachMode != .none, session != nil { startTmuxAttachTimer() }
            return
        }
        guard autoResumeReconnectBudget.consume() else {
            shouldAutoReconnectOnResume = false
            return
        }

        // A local notice: status and the connection report, never terminal output.
        let resumeStatus = backgroundDisconnectMessagePending ? "Attempting to resume SSH session" : "Reconnecting"
        if backgroundDisconnectMessagePending {
            recordEvent(kind: "resume.attempt", message: "Attempting to resume the SSH session.")
            backgroundDisconnectMessagePending = false
        }
        lifecycleState = .reconnecting
        connectionPhase = .reconnecting
        reconnectAttempt = 0
        scheduleReconnect(using: modelContext, status: resumeStatus)
    }

    func networkDidRestore(using modelContext: ModelContext) {
        if appInBackground { return }
        // Connected: the path may have changed under the socket. Check, don't assume.
        if isConnected {
            if connectionPhase == .connected {
                beginConnectionCheck(using: modelContext, reason: "The network was restored")
            }
            return
        }
        // Don't auto connect if user explicitly disconnected
        if userInitiatedDisconnect { return }
        // Reconnect only when the session was already expected to survive interruptions.
        if !shouldAutoReconnectOnResume, !isReconnectingAutomatically { return }
        reconnectAttempt = 0
        // An automatic attempt under way schedules the next one itself.
        if outputTask != nil, isReconnectingAutomatically { return }
        // If we are actively draining the previous session, reconnect right after it closes.
        if outputTask != nil {
            pendingReconnectContainer = modelContext.container
            pendingReconnectWithoutPersistentTmux = false
            return
        }
        if !isReconnectingAutomatically {
            guard autoResumeReconnectBudget.consume() else {
                shouldAutoReconnectOnResume = false
                return
            }
        }
        // Auto connect only if we were previously connected.
        // It relies on app backgrounding to set the backgroundDisconnectMessagePending or similar context,
        // but we can just attempt to connect if the view is in the foreground and not connected.
        recordEvent(kind: "network.restored", message: "Network restored. Attempting to reconnect.")
        lifecycleState = .reconnecting
        connectionPhase = .reconnecting
        scheduleReconnect(using: modelContext, status: "Network restored. Attempting to reconnect")
    }

    /// Moves a connected-looking session to "Checking connection" and asks the
    /// transport whether it still answers. The visible buffer is untouched. An
    /// answer confirms the session; silence, an error or a missing session sends
    /// it down the existing reconnect path. Any output also shows it as connected (see
    /// the output loop), so a lively shell never waits for the probe. The probe goes on
    /// then, because the output can be older than the interruption.
    private func beginConnectionCheck(using modelContext: ModelContext, reason: String) {
        connectionCheckTask?.cancel()
        receivedOutputDuringCheck = false
        let checkedSession = session
        let needsNetwork = activeConnectionTransport != .local
        let generation = connectionGeneration
        let container = modelContext.container
        lifecycleState = .reconnecting
        setConnectionPhase(.checkingConnection)
        sessionBadge = .paused
        connectionReport.lastStatus = "Checking connection"
        connectionReport.lastError = nil
        recordEvent(kind: "connection.check.started", message: "\(reason). Checking that the connection still responds.")

        connectionCheckTask = Task { @MainActor [weak self] in
            // A connection can survive a gap in the network. If it does not, the transport
            // notices by itself and the output ends.
            while needsNetwork, let self, !self.isNetworkAvailable() {
                guard !Task.isCancelled, self.connectionGeneration == generation else { return }
                if self.connectionPhase == .checkingConnection, self.statusText != Self.waitingForNetworkStatus {
                    self.setConnectionPhase(.checkingConnection, status: Self.waitingForNetworkStatus)
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard let self, !Task.isCancelled, self.connectionGeneration == generation else { return }
            if self.statusText == Self.waitingForNetworkStatus {
                self.setConnectionPhase(.checkingConnection)
            }
            let answer: Bool?
            if let checkedSession {
                answer = await checkedSession.checkConnectionLiveness()
            } else {
                answer = false
            }
            guard !Task.isCancelled, self.connectionGeneration == generation else { return }
            self.connectionCheckTask = nil
            guard self.isConnected,
                  self.connectionPhase == .checkingConnection || self.connectionPhase == .connected else { return }
            switch answer {
            case .some(true):
                self.clearQueuedReconnect()
                self.confirmConnection(evidence: "The connection answered a keepalive.")
            case nil:
                // Without a probe, output is the only sign of life there is.
                if self.receivedOutputDuringCheck { self.clearQueuedReconnect() }
                self.confirmConnection(evidence: "This transport has no probe of its own; relying on its own state.")
                // A shell on this device uses none of the SSH connections.
                if self.activeConnectionTransport != .local { await self.transport.probeConnections() }
            case .some(false):
                self.failConnectionCheck(session: checkedSession, container: container)
            }
        }
    }

    private static let waitingForNetworkStatus = "Waiting for the network"

    /// Output after a return can have waited here since before the interruption, so the queued
    /// reconnect stays until the probe has answered.
    /// The probe can also have failed already. What still drains then came before the loss.
    private func noteOutputAfterReturn() {
        guard !appInBackground, isConnected, connectionPhase != .reconnecting else { return }
        if connectionCheckTask != nil {
            receivedOutputDuringCheck = true
        } else if pendingReconnectContainer != nil {
            clearQueuedReconnect()
        }
    }

    /// Evidence arrived: a probe answer or output from the remote side.
    private func confirmConnection(evidence: String) {
        guard isConnected, connectionPhase == .checkingConnection else { return }
        lifecycleState = .connected
        connectionPhase = .connected
        statusText = nil
        sessionBadge = .connected
        connectionReport.lastStatus = "Connected"
        connectionReport.lastError = nil
        recordActivity()
        noteTelemetryConnected()
        recordEvent(kind: "connection.check.confirmed", message: evidence)
    }

    private func failConnectionCheck(session failedSession: (any TerminalTransportSession)?, container: ModelContainer) {
        recordEvent(
            kind: "connection.check.failed",
            message: "The connection did not respond. Reconnecting."
        )
        // The output loop sees the close and takes the existing path: a
        // persistent tmux session schedules its own backoff reconnect; otherwise
        // the queued resume runs, which needs its budget armed.
        let bypassedPersistentTmux = hasBypassedPersistentTmux
        let returnsToTmux = server.usePersistentTmux && !bypassedPersistentTmux
        pendingReconnectContainer = returnsToTmux ? nil : container
        pendingReconnectWithoutPersistentTmux = bypassedPersistentTmux
        shouldAutoReconnectOnResume = true
        if !autoResumeReconnectBudget.isArmed { autoResumeReconnectBudget.arm() }
        lifecycleState = .reconnecting
        setConnectionPhase(.reconnecting, status: "Connection did not respond. Reconnecting")
        connectionReport.lastError = "The connection did not respond to a check."
        sessionBadge = .paused
        guard let failedSession else {
            isConnected = false
            if returnsToTmux {
                scheduleReconnect(
                    using: ModelContext(container),
                    status: "Connection did not respond. Reconnecting",
                    allowActiveOutputTask: true
                )
            } else {
                resumePendingReconnectIfNeeded()
            }
            return
        }
        Task { await failedSession.close() }
    }

    /// Returns whether the shared SSH connections have to be probed. The session store does that once
    /// for all its sessions, because a probe goes to every open connection.
    func networkPathDidChange() -> Bool {
        guard isConnected else { return false }
        let type = NetworkMonitor.shared.connectionType
        let message = "Network path changed while connected: \(type)"
        recordEvent(kind: "network.path.changed", message: message)
        Log.sshInfo(message, serverID: server.id)
        return !isDemoModeEnabled && !userInitiatedDisconnect && activeConnectionTransport != .local
    }

    // MARK: - Port Forwarding

    private func restoreForwards(
        using config: ResolvedHostConfig?,
        server: ServerSnapshot,
        isRecovery: Bool,
        generation: UInt64,
        epoch: UInt64
    )
        async
    {
        // The restore task outlives a disconnect until its connection task
        // ends; stop writing forwards once this attempt is cancelled or replaced.
        guard !Task.isCancelled, connectionGeneration == generation, forwardEpoch == epoch else { return }
        let configured = ForwardingCoordinator.configuredForwards(config: config, server: server)
        for note in configured.notes {
            recordEvent(kind: "forward.config.skipped", message: note)
        }

        // Stop every old handle (a shell EOF or a failed check can leave a live
        // lease behind a row) and wait for pending stops, so the old listener
        // has released a fixed port before rebinding. The epoch stays: a manual
        // start this same attempt began (credentials are cached before the shell
        // opens) still belongs to this connection.
        // The rows of forwards that the user added stay in the list, because
        // nothing else remembers them: a connection that drops again before
        // their turn must still find them there.
        forwardRetryOnPortRelease.removeAll()
        let oldHandles = activeForwards.map(\.handle)
        activeForwards.removeAll { $0.source == .config }
        for index in activeForwards.indices where activeForwards[index].status == .active {
            activeForwards[index].status = .inactive
            activeForwards[index].lastError = nil
        }
        forwardError = nil
        stopForwardHandles(oldHandles, host: forwardHost)
        let waitingRows = recoveredNonConfigForwards(from: activeForwards)
        let oldRowIDs = Set(activeForwards.map(\.id))
        let ownsConnection = {
            !Task.isCancelled && self.connectionGeneration == generation && self.forwardEpoch == epoch
        }
        // Bounded: a stop stuck on a silent peer must not hold every restore.
        await waitForPendingForwardStops(limit: forwardStopWaitLimit)
        guard ownsConnection() else { return }
        // What listens on the address of this forward already: a manual start of
        // this connection that is still binding, or a row this connection added.
        let owner = { (forward: SSHForward) -> (forward: SSHForward, hasRow: Bool)? in
            let sameBind = { (other: SSHForward) in
                other.kind == forward.kind && other.bindAddress == forward.bindAddress && other.bindPort == forward.bindPort
            }
            for start in self.inFlightForwardStarts.values
            where start.generation == generation && start.epoch == epoch && sameBind(start.forward) {
                return (start.forward, false)
            }
            for row in self.activeForwards
            where !oldRowIDs.contains(row.id) && !row.isStoppedByUser && sameBind(row.forward) {
                return (row.forward, true)
            }
            return nil
        }
        // Puts a result in the place of the row that waited for it.
        let show = { (row: ForwardSession, waitingID: UUID?) in
            if let index = self.activeForwards.firstIndex(where: { $0.id == waitingID }) {
                self.activeForwards[index] = row
            } else {
                self.activeForwards.append(row)
            }
        }
        var total = 0

        var successfulCount = 0
        var skippedCount = 0
        var failedCount = 0
        var primaryIssue: String?

        // Dismissed while it was starting: nobody wants the forward any more.
        let isDismissed = { (waitingID: UUID?) -> Bool in
            guard let waitingID else { return false }
            return !self.activeForwards.contains { $0.id == waitingID }
        }

        // Returns nil when the result no longer matters.
        let attemptRestore = { (forward: SSHForward, source: ForwardSource, waitingID: UUID?) async -> Bool? in
            guard let host = self.cachedHost, let auth = self.cachedAuth else {
                let message = "Skipping \(self.describeForward(forward)) because the connection is no longer active."
                primaryIssue = primaryIssue ?? message
                show(Self.idleRow(for: forward, source: source, status: .inactive, message: "Connection is no longer active."), waitingID)
                self.recordEvent(kind: "forward.skipped", message: message)
                Log.forwardError(message, serverID: self.server.id)
                return false
            }

            do {
                let handle = try await self.transport.startForward(
                    host,
                    auth,
                    forward,
                    self.cachedProxyHops,
                    self.forwardAgentEnabled,
                    self.cachedAgentProvider,
                    self.cachedTimeouts,
                    self.keepAliveInterval
                )
                guard ownsConnection(), !isDismissed(waitingID) else {
                    await self.stopForwardHandles([handle], host: host)?.value
                    return nil
                }
                show(ForwardSession(handle: handle, forward: forward, source: source), waitingID)
                let actionKind = isRecovery ? "forward.restored" : "forward.start"
                let actionVerb = isRecovery ? "Restored" : "Started"
                self.recordEvent(
                    kind: actionKind,
                    message: "\(actionVerb) \(self.describeForward(forward)) from \(source.rawValue) configuration."
                )
                Log.forwardInfo("\(actionVerb) \(self.describeForward(forward))", serverID: self.server.id)
                return true
            } catch {
                guard ownsConnection(), !isDismissed(waitingID) else { return nil }
                let diagnostic = SSHDiagnostic.from(error)
                let actionVerb = isRecovery ? "restore" : "start"
                let message = "Failed to \(actionVerb) \(self.describeForward(forward)): \(diagnostic.summary)"
                primaryIssue = primaryIssue ?? message
                let failed = Self.idleRow(for: forward, source: source, status: .error, message: diagnostic.summary)
                show(failed, waitingID)
                // The port may still be held by an old listener whose stop is
                // late (or by a stale start not yet stopped): retry once then.
                self.forwardRetryOnPortRelease.insert(failed.id)
                self.recordEvent(kind: "forward.failed", message: message)
                Log.forwardError(message, serverID: self.server.id)
                return false
            }
        }

        var restores: [(forward: SSHForward, source: ForwardSource, waitingID: UUID?)] = []
        for forward in configured.forwards { restores.append((forward, .config, nil)) }
        for row in waitingRows { restores.append((row.forward, row.source, row.id)) }
        for (forward, source, waitingID) in restores {
            guard ownsConnection() else { return }
            // Dismissed, or started again by hand, while it waited for its turn.
            if isDismissed(waitingID) { continue }
            if source == .config, userStoppedForwards.contains(describeForward(forward)) {
                var row = Self.idleRow(for: forward, source: source, status: .inactive, message: nil)
                row.isStoppedByUser = true
                show(row, nil)
                continue
            }
            if let (other, hasRow) = owner(forward) {
                if ForwardingCoordinator.leadToSameTarget(other, forward) {
                    // The same forward runs already. One that is still starting may fail, so the
                    // waiting row stays until then.
                    if hasRow { activeForwards.removeAll { $0.id == waitingID } }
                    continue
                }
                total += 1
                failedCount += 1
                let message = "\(describeForward(forward)) was not started, because \(describeForward(other)) uses the same address and port."
                primaryIssue = primaryIssue ?? message
                show(Self.idleRow(for: forward, source: source, status: .error, message: message), waitingID)
                recordEvent(kind: "forward.failed", message: message)
                Log.forwardError(message, serverID: server.id)
                continue
            }
            let decision = ForwardingCoordinator.recoveryDecision(for: forward, serverID: server.id)
            switch decision.action {
            case .restore:
                guard let isStarted = await attemptRestore(forward, source, waitingID) else { continue }
                total += 1
                if isStarted {
                    successfulCount += 1
                } else {
                    failedCount += 1
                }
            case .skip:
                total += 1
                skippedCount += 1
                let message = "Skipped \(describeForward(forward)): \(decision.message)"
                primaryIssue = primaryIssue ?? message
                show(Self.idleRow(for: forward, source: source, status: .inactive, message: decision.message), waitingID)
                recordEvent(kind: "forward.skipped", message: message)
                Log.forwardInfo(message, serverID: server.id)
            }
        }

        guard ownsConnection() else { return }
        let summary = ForwardRestoreSummary(
            successfulCount: successfulCount,
            skippedCount: skippedCount,
            failedCount: failedCount,
            totalCount: total,
            isRecovery: isRecovery,
            primaryIssue: primaryIssue
        )
        if let message = summary.userMessage {
            forwardError = message
        } else if successfulCount > 0 {
            forwardError = nil
        }
    }

    /// A row without a listener. It waits for Retry and is not started again by itself.
    private static func idleRow(
        for forward: SSHForward,
        source: ForwardSource,
        status: ForwardSession.Status,
        message: String?
    ) -> ForwardSession {
        ForwardSession(
            handle: SSHForwardHandle(boundAddress: forward.bindAddress, boundPort: forward.bindPort),
            forward: forward,
            source: source,
            status: status,
            lastError: message,
            shouldAttemptRecovery: false
        )
    }

    /// Stopping a forward works without a login, so any host will do once the credentials are gone.
    private var forwardHost: SSHHost {
        cachedHost ?? SSHHost(hostname: server.hostname, port: server.port, username: server.username)
    }

    @MainActor
    @discardableResult
    func startForward(_ forward: SSHForward, source: ForwardSource) async -> ForwardSession? {
        if isDemoModeEnabled {
            return await startDemoForward(forward, source: source)
        }
        guard let host = cachedHost, let auth = cachedAuth else {
            forwardError = "No active connection."
            return nil
        }
        userStoppedForwards.remove(describeForward(forward))
        let generation = connectionGeneration
        let epoch = forwardEpoch
        let startID = UUID()
        inFlightForwardStarts[startID] = (forward, generation, epoch)
        do {
            let handle = try await transport.startForward(
                host,
                auth,
                forward,
                cachedProxyHops,
                forwardAgentEnabled,
                cachedAgentProvider,
                cachedTimeouts,
                keepAliveInterval
            )
            inFlightForwardStarts[startID] = nil
            // Disconnect, reconnect or a tmux failure tore the list down while
            // this start was pending: nothing owns the handle, so stop it.
            guard connectionGeneration == generation, forwardEpoch == epoch else {
                await stopForwardHandles([handle], host: host)?.value
                return nil
            }
            let session = ForwardSession(handle: handle, forward: forward, source: source)
            activeForwards.append(session)
            recordEvent(kind: "forward.start", message: "Started \(describeForward(forward)) from \(source.rawValue) configuration.")
            Log.forwardInfo("Started \(self.describeForward(forward))", serverID: server.id)
            let recoveredIndex = activeForwards.count - 1
            if shouldClearForwardErrorAfterRecovery(activeForwards: activeForwards, recoveredIndex: recoveredIndex) {
                forwardError = nil
            }
            return session
        } catch {
            inFlightForwardStarts[startID] = nil
            guard connectionGeneration == generation, forwardEpoch == epoch else { return nil }
            let diagnostic = SSHDiagnostic.from(error)
            forwardError = "\(diagnostic.summary) \(diagnostic.suggestion)"
            recordEvent(kind: "forward.failed", message: "Failed to start \(describeForward(forward)): \(diagnostic.summary)")
            Log.forwardError("Failed to start \(self.describeForward(forward)): \(diagnostic.summary)", serverID: server.id)
            return nil
        }
    }

    @MainActor
    @discardableResult
    func retryForward(_ session: ForwardSession) async -> ForwardSession? {
        guard forwardRetriesUnderWay.insert(session.id).inserted else { return nil }
        defer { forwardRetriesUnderWay.remove(session.id) }
        if isDemoModeEnabled {
            guard activeForwards.contains(where: { $0.id == session.id }) else { return nil }
            releaseDemoForward(session.id)
            return await startDemoForward(session.forward, source: session.source, replacing: session.id)
        }
        // This retry is the one the row was waiting for: the stop below may release its port.
        let waitedForItsPort = forwardRetryOnPortRelease.remove(session.id) != nil
        // The replaced row's handle may still hold a lease (and its port);
        // release it before the new start so no handle is dropped unstopped.
        if let host = cachedHost {
            let generation = connectionGeneration
            let epoch = forwardEpoch
            await stopForwardHandles([session.handle], host: host)?.value
            // Disconnect, a tmux failure or restore may have replaced the list
            // during the stop: an old row must not start on the new connection.
            guard connectionGeneration == generation, forwardEpoch == epoch,
                activeForwards.contains(where: { $0.id == session.id })
            else { return nil }
        }
        let generation = connectionGeneration
        let epoch = forwardEpoch
        let restarted = await startForward(session.forward, source: session.source)
        if let restarted {
            activeForwards.removeAll { $0.id == session.id }
            forwardError = remainingForwardIssueMessage(
                activeForwards: activeForwards,
                excluding: restarted.id
            )
            return restarted
        }

        // After the shell has ended, the row waits for the next connection as it is.
        guard connectionGeneration == generation, forwardEpoch == epoch,
              let index = activeForwards.firstIndex(where: { $0.id == session.id }) else {
            return nil
        }

        // The old listener may still hold the port.
        if waitedForItsPort { forwardRetryOnPortRelease.insert(session.id) }
        activeForwards[index].status = .error
        activeForwards[index].isStoppedByUser = false
        activeForwards[index].shouldAttemptRecovery = false
        activeForwards[index].lastError = retriedForwardFailureMessage(
            session: session,
            forwardError: forwardError
        )
        return nil
    }

    @MainActor
    func updateForwardStatus() async {
        // The forwards view polls every few seconds; skip a tick while one is in flight.
        guard !isDemoModeEnabled, !isRefreshingForwardStatus, let host = cachedHost else { return }
        isRefreshingForwardStatus = true
        defer { isRefreshingForwardStatus = false }

        let snapshot = activeForwards.map { (id: $0.id, handle: $0.handle) }
        for entry in snapshot {
            let isActive = await transport.checkForward(host, entry.handle)
            // Stop, retry, restore or disconnect can change the list during
            // the check: apply the result by identity, skip removed forwards.
            guard let i = activeForwards.firstIndex(where: { $0.id == entry.id }) else { continue }
            let session = activeForwards[i]
            if !isActive && session.status == .active {
                var updatedSession = session
                updatedSession.status = .inactive
                let message = inactiveForwardMessage(for: session.forward)
                updatedSession.lastError = "Forward is no longer active."
                activeForwards[i] = updatedSession
                forwardError = message
                recordEvent(kind: "forward.inactive", message: message)
                Log.forwardError(message, serverID: server.id)
            } else if isActive && session.status != .active {
                var updatedSession = session
                updatedSession.status = .active
                updatedSession.lastError = nil
                activeForwards[i] = updatedSession
                if shouldClearForwardErrorAfterRecovery(activeForwards: activeForwards, recoveredIndex: i) {
                    forwardError = nil
                }
            }
        }
    }

    @MainActor
    func stopForward(_ session: ForwardSession) async {
        if isDemoModeEnabled {
            activeForwards.removeAll { $0.id == session.id }
            releaseDemoForward(session.id)
            forwardError = remainingForwardIssueMessage(activeForwards: activeForwards)
            return
        }
        // Dismissing a failed row is not a wish to keep the forward stopped. A manual forward counts too:
        // it may have been saved to the server meanwhile, and would start again at the next reconnect.
        if session.status == .active {
            userStoppedForwards.insert(describeForward(session.forward))
        }
        forwardRetryOnPortRelease.remove(session.id)
        // Dismissing an inactive row still stops its handle: the row can hide a
        // live lease, and stopping a released handle is a no-op.
        await stopForwardHandles([session.handle], host: forwardHost)?.value
        if session.source == .config, session.status == .active,
           let index = activeForwards.firstIndex(where: { $0.id == session.id }) {
            // The row stays, because a configured forward can be started again only from there.
            activeForwards[index].status = .inactive
            activeForwards[index].lastError = nil
            activeForwards[index].isStoppedByUser = true
        } else {
            activeForwards.removeAll { $0.id == session.id }
        }
        forwardError = remainingForwardIssueMessage(activeForwards: activeForwards)
    }

    /// Empties the forward list now and returns the remote stops still owed,
    /// so a teardown that finishes late cannot wipe a newer connection's forwards.
    /// Every row's handle is stopped, not only active ones: an inactive row
    /// can still hold a lease, and stopping a released handle is a no-op.
    /// Bumps the forward epoch so a start still in flight is stopped on return.
    @discardableResult
    private func detachAllForwards() -> Task<Void, Never>? {
        forwardEpoch &+= 1
        forwardRetryOnPortRelease.removeAll()
        var handles: [SSHForwardHandle] = []
        if isDemoModeEnabled {
            for row in activeForwards { releaseDemoForward(row.id) }
        } else {
            handles = activeForwards.map(\.handle)
        }
        activeForwards = []
        forwardError = nil
        return stopForwardHandles(handles, host: forwardHost)
    }

    /// Like `detachAllForwards`, but the rows stay for the next connection.
    private func deactivateAllForwards(reason: String) {
        forwardEpoch &+= 1
        forwardRetryOnPortRelease.removeAll()
        for index in activeForwards.indices where activeForwards[index].status == .active {
            activeForwards[index].status = .inactive
            activeForwards[index].lastError = reason
        }
        stopForwardHandles(activeForwards.map(\.handle), host: forwardHost)
    }

    /// Starts the remote stops now and tracks them until they finish.
    @discardableResult
    private func stopForwardHandles(_ handles: [SSHForwardHandle], host: SSHHost) -> Task<Void, Never>? {
        // Nobody asks again for a handle that has no row any more.
        let known = Set((activeForwards.map(\.handle) + handles).map(\.id))
        stopsByHandle = stopsByHandle.filter { known.contains($0.key) }
        let running = handles.compactMap { stopsByHandle[$0.id] }
        let unstopped = handles.filter { stopsByHandle[$0.id] == nil }
        guard !unstopped.isEmpty else {
            guard !running.isEmpty else { return nil }
            return Task { for stop in running { await stop.value } }
        }
        let token = UUID()
        let transport = self.transport
        let task = Task { @MainActor [weak self] in
            // Independent handles stop concurrently: a remote cancel waiting on
            // a silent peer must not keep a local listener bound behind it.
            await withTaskGroup(of: Void.self) { group in
                for handle in unstopped {
                    group.addTask { await transport.stopForward(host, handle) }
                }
            }
            guard let self else { return }
            self.pendingForwardStops[token] = nil
            self.retryForwardsBlocked(byStopped: unstopped)
            for stop in running { await stop.value }
        }
        pendingForwardStops[token] = task
        for handle in unstopped { stopsByHandle[handle.id] = task }
        return task
    }

    /// Retries, once each, the rows restore left in error on a port one of
    /// these now-stopped handles held.
    private func retryForwardsBlocked(byStopped handles: [SSHForwardHandle]) {
        guard !forwardRetryOnPortRelease.isEmpty else { return }
        let ports = Set(handles.compactMap(\.boundPort))
        let blocked = activeForwards.filter {
            $0.status == .error && forwardRetryOnPortRelease.contains($0.id) && ports.contains($0.forward.bindPort)
        }
        for row in blocked {
            forwardRetryOnPortRelease.remove(row.id)
            recordEvent(kind: "forward.retry", message: "Retrying \(describeForward(row.forward)) after its port was released.")
            Task { @MainActor [weak self] in
                // A disconnect or restore before this runs removed the row.
                guard let self, self.activeForwards.contains(where: { $0.id == row.id }) else { return }
                _ = await self.retryForward(row)
            }
        }
    }

    /// Waits for the pending stops, at most `limit` in total.
    private func waitForPendingForwardStops(limit: Duration) async {
        let tasks = Array(pendingForwardStops.values)
        guard !tasks.isEmpty else { return }
        let latch = ForwardStopWaitLatch()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            latch.install(continuation)
            let timer = Task {
                try? await Task.sleep(for: limit)
                latch.resume(timedOut: true)
            }
            Task {
                for task in tasks {
                    await task.value
                }
                latch.resume(timedOut: false)
                timer.cancel()
            }
        }
        if latch.didTimeOut {
            let message = "Forward stops still pending after \(limit); restoring forwards anyway."
            recordEvent(kind: "forward.stop.timeout", message: message)
            Log.forwardInfo(message, serverID: server.id)
        }
    }

    private func beginConnectionGeneration() -> UInt64 {
        connectionGeneration &+= 1
        invalidateReportedRemoteFolder()
        // The rest of a marker can only come from the same connection.
        heldOutputTask?.cancel()
        runtimeMarkerFilter = TmuxRuntimeMarkerFilter()
        return connectionGeneration
    }

    private func markActiveForwardsInactive(reason: String) {
        // A start that is still under way belongs to the shell that has just ended.
        forwardEpoch &+= 1
        forwardRetryOnPortRelease.removeAll()
        guard activeForwards.contains(where: { $0.status == .active }) else { return }
        // The shell ending does not end a forward's own pool lease. The row
        // stays (inactive, recoverable on reconnect) but its handle is stopped
        // now, so neither a later close nor a reconnect can orphan the listener.
        var handles: [SSHForwardHandle] = []
        for index in activeForwards.indices where activeForwards[index].status == .active {
            handles.append(activeForwards[index].handle)
            activeForwards[index].status = .inactive
            activeForwards[index].lastError = reason
        }
        if !isDemoModeEnabled {
            stopForwardHandles(handles, host: forwardHost)
        }
        recordEvent(kind: "forward.inactive", message: "Marked active forwards inactive after \(reason).")
        Log.forwardInfo("Marked active forwards inactive after \(reason)", serverID: server.id)
    }

    private func failPendingTmuxAttach(
        result: TmuxAttachResult,
        statusText: String,
        lastStatus: String,
        lastError: String,
        eventKind: String,
        eventMessage: String
    ) {
        clearPendingTmuxAttach()
        // The next attempt would get the same answer and hide this one, so a return to the app must not
        // make it. A Reconnect that the user pressed still runs.
        let requestedReconnect = userReconnectPending ? pendingReconnectContainer : nil
        let requestedWithoutTmux = pendingReconnectWithoutPersistentTmux
        clearQueuedReconnect()
        if requestedReconnect != nil {
            pendingReconnectContainer = requestedReconnect
            pendingReconnectWithoutPersistentTmux = requestedWithoutTmux
        }
        establishedSessionKind = nil
        isReconnectingAutomatically = false
        isConnected = false
        lifecycleState = .failed
        connectionPhase = .failed
        sessionBadge = .error
        showReconnectPrompt = !userReconnectPending
        pendingTmuxRecoveryResult = result
        self.statusText = statusText
        connectionReport.lastStatus = lastStatus
        connectionReport.lastError = lastError
        recordEvent(kind: eventKind, message: eventMessage)
        let currentSession = session
        // The rows stay, so that the next connection starts the forwards that the user added by hand.
        // Their stops go on by themselves: a server that answers none of them must not hold the shell
        // open, because a new connection waits until it has closed.
        deactivateAllForwards(reason: "connection closed")
        Task { await currentSession?.close() }
    }

    /// One such close can be a network drop, which the reconnect cures. After a few in a
    /// row the server is the cause: stop trying and show what it said.
    private func noteShellClosedBeforeTmuxAttach() {
        unconfirmedAttachCount += 1
        guard unconfirmedAttachCount >= Self.unconfirmedAttachLimit else { return }
        feedTerminal(pendingTmuxAttachOutputBuffer)
        let presentation = tmuxFailurePresentation(for: .attachFailed)
        failPendingTmuxAttach(
            result: .attachFailed,
            statusText: presentation.statusText,
            lastStatus: presentation.lastStatus,
            lastError: presentation.lastError,
            eventKind: presentation.eventKind,
            eventMessage: presentation.eventMessage
        )
    }

    /// The session ended without the loader. A restricted account can do that while its login
    /// shell works, so the next connection types the command there.
    private func noteLoaderIgnored() {
        serverIgnoresTerminalCommand = true
        let message = "The server did not run the command that starts tmux. The next connection types it into the login shell."
        recordEvent(kind: "tmux.attach.commandIgnored", message: message)
        Log.sessionInfo(message, serverID: server.id)
    }

    /// The message for a session that ended because the user left it, or nil when the
    /// connection was lost. Any exit status counts, because a shell passes on the status of its
    /// last command.
    private func normalEndMessage(of endedSession: any TerminalTransportSession) -> String? {
        guard let kind = establishedSessionKind else { return nil }
        if !closedAfterTmuxClientEnd {
            switch endedSession.end {
            case .exited:
                break
            case .signalled, .connectionLost, .closedLocally, nil:
                return nil
            }
        }
        guard kind == .persistentTmux else { return "Session ended." }
        switch tmuxClientEnd {
        case .detached:
            return "Detached from tmux. The session keeps running on the server."
        case .sessionEnded:
            return "The tmux session has ended."
        case nil:
            return "The tmux client has stopped. Reconnect to check the session."
        }
    }

    /// The attach script reported that the tmux client stopped. The shell around it exits by
    /// itself, except the login shell into which the loader was typed: close that one, so
    /// nobody works on in it under the tmux label.
    private func noteTmuxClientStopped(_ end: TmuxClientEnd?) {
        tmuxClientEnd = end
        guard let session, session.needsTypedCommand || serverIgnoresTerminalCommand else { return }
        closedAfterTmuxClientEnd = true
        Task { await session.close() }
    }

    private func scheduleReconnect(using modelContext: ModelContext, status: String, allowActiveOutputTask: Bool = false) {
        guard !isDemoModeEnabled, !userInitiatedDisconnect, !isConnected else { return }

        if !allowActiveOutputTask && outputTask != nil {
            return
        }

        reconnectTask?.cancel()
        isReconnectingAutomatically = true
        reconnectAttempt += 1
        let attempt = reconnectAttempt
        // SSHCore's tested backoff policy; jitter de-synchronizes multi-session
        // reconnect storms after a shared network-restore event.
        let delaySeconds = ExponentialBackoff.default.delay(
            forAttempt: attempt,
            randomFraction: Double.random(in: -1...1)
        )
        lifecycleState = .reconnecting
        let delayNote = delaySeconds >= 1 ? " in \(Int(delaySeconds.rounded()))s" : ""
        setConnectionPhase(
            .reconnecting,
            status: attempt > 1 ? "Reconnecting (attempt \(attempt))\(delayNote)" : status
        )
        recordEvent(
            kind: "reconnect.scheduled",
            message: "Reconnect attempt \(attempt) scheduled in \(Int(delaySeconds))s."
        )

        reconnectTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if delaySeconds > 0 {
                await self.waitToReconnect(delaySeconds)
            }
            guard !Task.isCancelled,
                  !self.userInitiatedDisconnect,
                  !self.isConnected else { return }
            if !allowActiveOutputTask && self.outputTask != nil {
                return
            }
            if self.appInBackground {
                self.deferReconnectToForeground()
                return
            }
            self.connect(using: modelContext)
        }
    }

    private func startStallWatchdog() {
        stopStallWatchdog()
        guard let idleTimeout = AppSettings.shared.idleTimeout.interval else { return }

        stallWatchdogTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { break }
                await self?.closeIfIdle(after: idleTimeout)
            }
        }
    }

    /// A planned disconnect under the user's idle policy. A quiet terminal is not a failed one,
    /// so this is not an error.
    func closeIfIdle(after idleTimeout: TimeInterval) async {
        let generation = connectionGeneration
        let isIdle = { () -> Bool in
            self.connectionGeneration == generation
                && self.isConnected
                && self.outputTask != nil
                && self.connectionPhase == .connected
                && !self.appInBackground
                && self.hasExceededIdleTimeout(idleTimeout, now: Date())
        }
        guard isIdle() else { return }
        if await hasForwardInUse() {
            recordActivity()
            return
        }
        // The user may have typed, or left the app, in the meantime.
        guard isIdle() else { return }

        let message = idleDisconnectStatusMessage(after: idleTimeout)
        idleDisconnectMessage = message
        // A reconnect queued by an earlier return to the app would open the session again.
        clearQueuedReconnect()
        connectionCheckTask?.cancel()
        connectionCheckTask = nil
        lifecycleState = .idle
        setConnectionPhase(.idle, status: message)
        sessionBadge = .paused
        showReconnectPrompt = true
        connectionReport.lastStatus = message
        connectionReport.lastError = nil
        recordEvent(kind: "idle.disconnect", message: message + ".")
        stopStallWatchdog()
        let currentSession = session
        Task {
            await currentSession?.close()
        }
    }

    /// Someone can work through a forward while the terminal is quiet. A web preview counts for as
    /// long as its forward runs, because a page that is only being read sends nothing.
    private func hasForwardInUse() async -> Bool {
        for session in activeForwards where session.status == .active {
            if session.source == .preview { return true }
            if await transport.forwardIsInUse(session.handle) { return true }
        }
        return false
    }

    private func stopStallWatchdog() {
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
    }

    private func beginPendingTmuxAttach(resumedConnection: Bool) {
        clearPendingTmuxAttach()
        pendingTmuxAttachMode = resumedConnection ? .resumed : .initial
        tmuxResumeCoordinator = TmuxResumeCoordinator()
        suppressTerminalDeviceAttributesUntil = Date().addingTimeInterval(8)
        lifecycleState = .attachingTmux
        connectionPhase = .attachingTmux
        pendingTmuxRecoveryResult = nil
        statusText = resumedConnection ? "Restoring tmux session" : "Attaching tmux session"
        sessionBadge = resumedConnection ? .paused : nil
        connectionReport.lastStatus = resumedConnection ? "Transport reconnected" : "Transport connected"
        connectionReport.lastError = nil
        startTmuxAttachTimer()
    }

    private func startTmuxAttachTimer() {
        pendingTmuxAttachTask?.cancel()
        pendingTmuxAttachTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: self.persistentTmuxAttachTimeout)
            // A cancelled timer wakes early; it must not fail a newer attach.
            guard !Task.isCancelled else { return }
            await MainActor.run {
                // In the background nothing is decided. The return starts the time again.
                guard self.pendingTmuxAttachMode != .none, self.session != nil, !self.appInBackground else { return }
                // The server may be waiting for an answer, such as a new password. Show it.
                self.feedTerminal(self.pendingTmuxAttachOutputBuffer)
                let commandNeverRan = self.pendingTmuxScript != nil
                self.failPendingTmuxAttach(
                    result: .attachFailed,
                    statusText: "Timed out waiting for tmux attach confirmation.",
                    lastStatus: "tmux attach timed out",
                    lastError: commandNeverRan
                        ? "The server did not run the command that starts tmux. The terminal shows what the server printed instead."
                        : "Persistent tmux session did not confirm that the client attached.",
                    eventKind: "tmux.attach.timeout",
                    eventMessage: "Timed out waiting for persistent tmux attach confirmation."
                )
            }
        }
    }

    private func noteShell(in kind: EstablishedSessionKind, isNew: Bool) {
        if isNew || !newestShellIsInTmux { shellGeneration &+= 1 }
        newestShellIsInTmux = kind == .persistentTmux
    }

    private func finishTransportConnection(
        resumedConnection: Bool,
        kind: EstablishedSessionKind,
        createdNewTmuxSession: Bool = false
    ) {
        if kind == .persistentTmux {
            hasConfirmedPersistentTmux = true
            suppressTerminalDeviceAttributesUntil = Date().addingTimeInterval(3)
        }
        bypassPersistentTmuxForNextConnect = false
        hasEstablishedSession = true
        isReconnectingAutomatically = false
        reconnectAttempt = 0
        unconfirmedAttachCount = 0
        // This connection also answers a Reconnect pressed while it was being made.
        reconnectTask?.cancel()
        userReconnectPending = false
        showReconnectPrompt = false
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        noteShell(in: kind, isNew: kind != .persistentTmux || createdNewTmuxSession)
        // Before isConnected: the session store reads the kind when that changes.
        establishedSessionKind = kind
        isConnected = true
        lifecycleState = .connected
        connectionPhase = .connected
        noteTelemetryConnected()
        // Only tmux brings the earlier shell back. Without it the folder, the variables and the
        // running program are gone, although the old text is still above the new prompt.
        let replacedShell = resumedConnection && kind == .plainShell
        sessionBadge = resumedConnection && !replacedShell ? .reconnected : .connected
        connectionReport.lastStatus = "Connected"
        connectionReport.lastError = nil
        pendingTmuxRecoveryResult = nil
        heldNotice = createdNewTmuxSession
            ? "Started a new tmux session."
            : replacedShell ? "Connected again in a new shell. The earlier shell ended." : nil
        let resumedStatus = "Reconnected."
        statusText = heldNotice ?? (resumedConnection ? resumedStatus : nil)
        if kind == .persistentTmux {
            recordEvent(
                kind: createdNewTmuxSession ? "tmux.session.created" : "tmux.attach.success",
                message: createdNewTmuxSession
                    ? "Created a new persistent tmux session."
                    : resumedConnection
                        ? "Reattached to the persistent tmux session."
                        : "Attached to the persistent tmux session."
            )
        }
        if replacedShell {
            recordEvent(kind: "shell.replaced", message: "Connected again in a new shell. The earlier shell ended.")
            clearHeldNotice(after: 6)
        } else if createdNewTmuxSession {
            clearHeldNotice(after: 3)
        } else if resumedConnection {
            clearTransientStatus(resumedStatus, after: 2.5)
        }
        if appInBackground {
            deferReconnectToForeground()
        } else {
            shouldAutoReconnectOnResume = false
            autoResumeReconnectBudget.clear()
            backgroundDisconnectMessagePending = false
        }
    }

    private func resolvePendingTmuxAttachIfNeeded(from chunk: [UInt8]) -> [UInt8] {
        guard pendingTmuxAttachMode != .none else { return chunk }

        var coordinator = tmuxResumeCoordinator ?? TmuxResumeCoordinator()
        let result = coordinator.consume(chunk)
        tmuxResumeCoordinator = coordinator
        pendingTmuxAttachOutputBuffer = result.cleanedOutput
        if result.startupCommandFailed {
            pendingTmuxStartupCommandFailure = true
        }
        if result.scriptReady, let script = pendingTmuxScript {
            pendingTmuxScript = nil
            transmit(Array(TmuxSessionPlan.scriptInput(for: script).utf8)[...])
        }

        if result.attachResult == .attached || result.attachResult == .created {
            // Only a confirmed reattach to the existing session counts as resumed.
            let createdNew = result.attachResult == .created
            let resumedConnection = pendingTmuxAttachMode == .resumed && !createdNew
            let attachedOutput = result.cleanedOutput
            clearPendingTmuxAttach()
            finishTransportConnection(
                resumedConnection: resumedConnection,
                kind: .persistentTmux,
                createdNewTmuxSession: createdNew
            )
            connectionReport.lastStatus = createdNew
                ? "Started a new tmux session"
                : resumedConnection
                    ? "Reattached to persistent tmux session"
                    : "Attached to persistent tmux session"
            // Startup commands only run in a session this connection created.
            if createdNew { reportSkippedStartupSnippets() }
            presentStartupCommandFailureIfNeeded()
            if let end = result.clientEnd { noteTmuxClientStopped(end) }
            return attachedOutput
        }

        if let failure = result.attachResult {
            let presentation = tmuxFailurePresentation(for: failure)
            failPendingTmuxAttach(
                result: failure,
                statusText: presentation.statusText,
                lastStatus: presentation.lastStatus,
                lastError: presentation.lastError,
                eventKind: presentation.eventKind,
                eventMessage: presentation.eventMessage
            )
            return result.cleanedOutput
        }
        return []
    }

    private func describeForward(_ forward: SSHForward) -> String {
        switch forward.kind {
        case .local:
            return "L \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
        case .remote:
            return "R \(forward.bindAddress):\(forward.bindPort) -> \(forward.targetHost ?? "?"):\(forward.targetPort ?? 0)"
        case .dynamic:
            return "D \(forward.bindAddress):\(forward.bindPort)"
        }
    }

    private func recordEvent(kind: String, message: String) {
        if kind == "forward.start" { TermexTelemetry.feature(.portForward) }
        eventStore.record(serverID: server.id, kind: kind, message: message)
    }

    func requestReconnect(using modelContext: ModelContext) {
        requestReconnect(using: modelContext, withoutPersistentTmux: false)
    }

    /// The user's explicit choice after "session gone": reconnect and create a new tmux session.
    func requestStartNewTmuxSession(using modelContext: ModelContext) {
        guard pendingTmuxRecoveryResult == .sessionGone else { return }
        startNewTmuxForNextConnect = true
        requestReconnect(using: modelContext, withoutPersistentTmux: false)
    }

    func requestReconnectWithoutTmux(using modelContext: ModelContext) {
        requestReconnect(using: modelContext, withoutPersistentTmux: true)
    }

    private func requestReconnect(using modelContext: ModelContext, withoutPersistentTmux: Bool) {
        showReconnectPrompt = false
        pendingTmuxRecoveryResult = nil
        userReconnectPending = true
        isReconnectingAutomatically = false
        reconnectAttempt = 0
        unconfirmedAttachCount = 0
        if withoutPersistentTmux {
            bypassPersistentTmuxForNextConnect = true
        }
        reconnectTask?.cancel()
        let generation = connectionGeneration
        reconnectTask = Task { @MainActor [weak self] in
            // Disconnect or tab close cancels this task (and bumps the
            // generation); it must then never start an SSH attempt.
            guard let self, !Task.isCancelled, self.connectionGeneration == generation else { return }
            for _ in 0..<20 where self.outputTask != nil {
                try? await Task.sleep(for: self.manualReconnectPollInterval)
                guard !Task.isCancelled, self.connectionGeneration == generation else { return }
            }
            guard self.outputTask == nil else {
                let message = "Reconnect is still waiting for the previous session to close."
                self.pendingReconnectContainer = modelContext.container
                self.pendingReconnectWithoutPersistentTmux = withoutPersistentTmux
                self.statusText = message
                self.connectionReport.lastStatus = message
                self.connectionReport.lastError = nil
                self.showReconnectPrompt = true
                return
            }
            if self.appInBackground {
                self.deferReconnectToForeground()
                return
            }
            self.connect(using: modelContext)
        }
    }

    private func resumePendingReconnectIfNeeded() {
        guard let container = pendingReconnectContainer else { return }
        guard outputTask == nil, !isConnected, !userInitiatedDisconnect else { return }

        let withoutPersistentTmux = pendingReconnectWithoutPersistentTmux
        if appInBackground {
            pendingReconnectContainer = nil
            pendingReconnectWithoutPersistentTmux = false
            if withoutPersistentTmux {
                bypassPersistentTmuxForNextConnect = true
            }
            deferReconnectToForeground()
            return
        }
        if shouldAutoReconnectOnResume {
            guard autoResumeReconnectBudget.consume() else {
                shouldAutoReconnectOnResume = false
                pendingReconnectContainer = nil
                pendingReconnectWithoutPersistentTmux = false
                return
            }
            isReconnectingAutomatically = true
        }
        pendingReconnectContainer = nil
        pendingReconnectWithoutPersistentTmux = false
        showReconnectPrompt = false
        if withoutPersistentTmux {
            bypassPersistentTmuxForNextConnect = true
        }
        connect(using: ModelContext(container))
    }

    func recordActivity(at date: Date = Date()) {
        lastActivityDate = date
    }

    func hasExceededIdleTimeout(_ timeout: TimeInterval, now: Date = Date()) -> Bool {
        now.timeIntervalSince(lastActivityDate) >= timeout
    }

    // MARK: - Passphrase

    /// Prompts are scoped to their connection attempt: a cancelled or
    /// superseded attempt fails out with nil and never touches the prompt or
    /// continuation of the current one.
    func requestPassphrase(for key: KeyPrompt, generation: UInt64) async -> String? {
        if let cached = KeyUnlockCache.shared.passphrase(for: key.keychainID) {
            return cached
        }
        guard !Task.isCancelled, connectionGeneration == generation else { return nil }

        let requestID = UUID()
        let weakSelf = WeakBox(self)
        return await withTaskCancellationHandler(
            operation: {
                await withCheckedContinuation { continuation in
                    guard !Task.isCancelled, connectionGeneration == generation else {
                        continuation.resume(returning: nil)
                        return
                    }
                    // One prompt at a time: an earlier request of this attempt fails out.
                    cancelPassphrase()
                    passphraseRequestID = requestID
                    passphraseContinuation = continuation
                    passphrasePrompt = PassphrasePrompt(
                        keychainID: key.keychainID,
                        message: "Enter passphrase for \(key.displayName)"
                    )
                    // Another pane may get the passphrase of the same key first.
                    passphraseWaiter = KeyUnlockCache.shared.whenPassphraseIsStored(for: key.keychainID) { [weak self] passphrase in
                        guard let self, self.passphraseRequestID == requestID else { return }
                        self.answerPassphrase(passphrase)
                    }
                }
            },
            onCancel: {
                Task { @MainActor in
                    weakSelf.value?.cancelPassphrase(requestID: requestID)
                }
            })
    }

    func submitPassphrase() {
        guard passphrasePrompt != nil else { return }
        // The resolver caches it once it has opened the key, so that a wrong one reaches no other pane.
        answerPassphrase(passphraseEntry)
    }

    private func answerPassphrase(_ passphrase: String) {
        passphraseEntry = ""
        passphrasePrompt = nil
        passphraseRequestID = nil
        stopWaitingForPassphrase()
        let continuation = passphraseContinuation
        passphraseContinuation = nil
        continuation?.resume(returning: passphrase)
    }

    private func stopWaitingForPassphrase() {
        if let passphraseWaiter {
            KeyUnlockCache.shared.cancelWaiter(passphraseWaiter)
        }
        passphraseWaiter = nil
    }

    func cancelPassphrase() {
        passphrasePrompt = nil
        passphraseEntry = ""
        passphraseRequestID = nil
        stopWaitingForPassphrase()
        let continuation = passphraseContinuation
        passphraseContinuation = nil
        continuation?.resume(returning: nil)
    }

    private func cancelPassphrase(requestID: UUID) {
        guard passphraseRequestID == requestID else { return }
        cancelPassphrase()
    }

    // MARK: - Demo Mode

    private var isDemoModeEnabled: Bool {
        isDemoModeEnabledProvider()
    }

    /// Shows the row at once and returns it when it is active. A remote or dynamic forward is only simulated.
    /// A local one opens a listener for the web preview, so it becomes active when that listener is ready.
    private func startDemoForward(
        _ forward: SSHForward,
        source: ForwardSource,
        replacing replacedID: UUID? = nil
    ) async -> ForwardSession? {
        let row = ForwardSession(
            handle: SSHForwardHandle(boundAddress: forward.bindAddress, boundPort: forward.bindPort),
            forward: forward,
            source: source,
            status: forward.kind == .local ? .starting : .active
        )
        if let index = activeForwards.firstIndex(where: { $0.id == replacedID }) {
            activeForwards[index] = row
        } else {
            activeForwards.append(row)
        }
        forwardError = remainingForwardIssueMessage(activeForwards: activeForwards)
        guard row.status == .starting else {
            recordDemoForwardStart(row)
            return row
        }

        // A quick reconnect or retry asks for the port that the old listener is still giving up.
        while let closing = demoForwardClosings.values.first {
            await closing.value
        }
        guard activeForwards.contains(where: { $0.id == row.id }) else { return nil }
        let listener = makeDemoForwardListener(forward.bindPort) { [weak self] event in
            self?.demoForwardListenerDidChange(event, for: row.id)
        }
        guard let listener else {
            demoForwardListenerDidChange(.failed, for: row.id)
            return nil
        }
        demoForwardListeners[row.id] = listener
        await withCheckedContinuation { demoForwardWaiters[row.id] = $0 }
        return activeForwards.first { $0.id == row.id && $0.status == .active }
    }

    /// Every start has a row ID of its own, so an event that comes after a stop, a retry or a disconnect
    /// finds no row and changes nothing.
    private func demoForwardListenerDidChange(_ event: DemoForwardListenerEvent, for id: UUID) {
        guard let index = activeForwards.firstIndex(where: { $0.id == id }) else { return }
        let row = activeForwards[index]
        switch event {
        case .ready:
            guard row.status == .starting else { return }
            activeForwards[index].status = .active
            recordDemoForwardStart(row)
            demoForwardWaiters.removeValue(forKey: id)?.resume()
        case .failed:
            guard row.requiresRemoteStop else { return }
            let port = row.forward.bindPort
            let message = row.status == .starting
                ? "The demo preview could not start on port \(port). Retry, or use another port."
                : "The demo preview on port \(port) stopped. Retry to start it again."
            activeForwards[index].status = .error
            activeForwards[index].lastError = message
            forwardError = message
            recordEvent(kind: "forward.failed", message: "Simulated \(describeForward(row.forward)): \(message)")
            releaseDemoForward(id)
        }
    }

    private func recordDemoForwardStart(_ row: ForwardSession) {
        recordEvent(
            kind: "forward.start",
            message: "Started simulated \(describeForward(row.forward)) from \(row.source.rawValue) configuration."
        )
    }

    /// `generation` is that of the demo session that asked for the forwards; a later one starts its own.
    /// `exit` ends the session without a new generation, so the connection is checked too.
    private func startDemoConfiguredForwards(generation: UInt64) async {
        let forwards = ForwardingCoordinator.configuredForwards(config: nil, server: ServerSnapshot(server: server)).forwards
        for forward in forwards {
            guard connectionGeneration == generation, isConnected else { return }
            guard !activeForwards.contains(where: { $0.forward.bindPort == forward.bindPort }) else { continue }
            _ = await startDemoForward(forward, source: .config)
        }
    }

    /// Closes the listener of a row, if it has one, and ends the start that waits for it.
    private func releaseDemoForward(_ id: UUID) {
        if let listener = demoForwardListeners.removeValue(forKey: id) {
            listener.stop()
            demoForwardClosings[id] = Task { [weak self] in
                await listener.waitUntilClosed()
                self?.demoForwardClosings[id] = nil
            }
        }
        demoForwardWaiters.removeValue(forKey: id)?.resume()
    }

    // MARK: - Status

    private func clearHeldNotice(after delay: TimeInterval) {
        let generation = connectionGeneration
        let wait = waitToClearStatus
        Task { @MainActor [weak self] in
            await wait(delay)
            guard let self, self.connectionGeneration == generation, let notice = self.heldNotice else { return }
            self.heldNotice = nil
            if self.statusText == notice {
                self.statusText = nil
            }
        }
    }

    /// Clears only the text it was started for. A connection that drops again keeps its badge and,
    /// until the next attempt, its generation, so neither shows that a newer status took over.
    private func clearTransientStatus(_ status: String, after delay: TimeInterval) {
        let generation = connectionGeneration
        let wait = waitToClearStatus
        Task { @MainActor [weak self] in
            await wait(delay)
            guard let self, self.connectionGeneration == generation, self.statusText == status else { return }
            self.statusText = nil
        }
    }

    private func consumeRuntimeTmuxMarkersIfNeeded(from chunk: [UInt8]) -> [UInt8] {
        guard !chunk.isEmpty else { return chunk }
        let (output, markers) = runtimeMarkerFilter.consume(
            chunk, holdsPartialMarkers: establishedSessionKind == .persistentTmux
        )
        showHeldOutputSoon()
        guard let resolution = markers else { return output }
        if resolution.startupCommandFailed {
            pendingTmuxStartupCommandFailure = true
            presentStartupCommandFailureIfNeeded()
        }
        if establishedSessionKind == .persistentTmux,
           resolution.clientEnd != nil || resolution.attachResult == .attachFailed {
            noteTmuxClientStopped(resolution.clientEnd)
        }
        return output
    }

    /// Shows output that is held back as a possible marker when the rest does not come.
    private func showHeldOutputSoon() {
        heldOutputTask?.cancel()
        heldOutputTask = nil
        guard runtimeMarkerFilter.isHoldingOutput else { return }
        let delay = runtimeMarkerFilter.isProbablyMarker ? Self.heldMarkerDelay : Self.heldOutputDelay
        heldOutputTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            // Cancelled when more output came or the connection ended.
            guard !Task.isCancelled, let self else { return }
            self.feedTerminal(self.takeHeldOutput())
        }
    }

    private func takeHeldOutput() -> [UInt8] {
        heldOutputTask?.cancel()
        heldOutputTask = nil
        return runtimeMarkerFilter.showHeldOutput()
    }

    private func presentStartupCommandFailureIfNeeded() {
        guard pendingTmuxStartupCommandFailure, !didPresentTmuxStartupCommandFailure else { return }
        didPresentTmuxStartupCommandFailure = true
        pendingTmuxStartupCommandFailure = false
        connectionReport.lastError = "Startup command failed in the persistent tmux session."
        recordEvent(
            kind: "tmux.startup.failed",
            message: "Startup command failed after tmux attached."
        )
        errorMessage = "Startup command failed after tmux attached."
    }

    private func tmuxFailurePresentation(for result: TmuxAttachResult) -> (
        statusText: String,
        lastStatus: String,
        lastError: String,
        eventKind: String,
        eventMessage: String
    ) {
        switch result {
        case .created:
            return (
                "Started a new tmux session.",
                "tmux session created",
                "",
                "tmux.session.created",
                "Created a new persistent tmux session."
            )
        case .sessionGone:
            return (
                "The saved tmux session has ended.",
                "tmux session gone",
                "The saved tmux session is no longer running on the remote host. Nothing was created.",
                "tmux.session.gone",
                "Persistent tmux session was missing or finished on restore; no new session was started."
            )
        case .attached:
            return (
                "Attached to tmux session.",
                "tmux attached",
                "",
                "tmux.attach.success",
                "Persistent tmux session attached."
            )
        case .tmuxMissing:
            return (
                "tmux is not installed on this server.",
                "tmux missing",
                "Persistent tmux requires tmux to be installed on the remote host.",
                "tmux.attach.tmuxMissing",
                "Persistent tmux is unavailable because tmux is not installed on the remote host."
            )
        case .tmuxTooOld:
            return (
                "tmux on this server is too old.",
                "tmux too old",
                "Persistent tmux requires tmux \(TmuxSessionPlan.minimumTmuxVersion) or later on the remote host.",
                "tmux.attach.tooOld",
                "Persistent tmux is unavailable because tmux on the remote host is too old."
            )
        case .attachFailed:
            return (
                "Failed to restore tmux session.",
                "tmux attach failed",
                "Persistent tmux session could not be attached.",
                "tmux.attach.failed",
                "Persistent tmux session could not be attached."
            )
        case .workingDirectoryMissing:
            return (
                "tmux start directory is missing.",
                "tmux directory missing",
                "The configured tmux working directory does not exist on the remote host.",
                "tmux.attach.directoryMissing",
                "Persistent tmux working directory is missing on the remote host."
            )
        case .startupCommandFailed:
            return (
                "tmux startup command failed.",
                "tmux startup failed",
                "The startup command failed inside the persistent tmux session.",
                "tmux.attach.startupFailed",
                "Persistent tmux startup command failed."
            )
        }
    }
}

/// Resumes a continuation once, from whichever of the stop waiter and the
/// deadline timer finishes first.
private final class ForwardStopWaitLatch: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var resumed = false
    private var timedOut = false

    var didTimeOut: Bool { lock.withLock { timedOut } }

    func install(_ continuation: CheckedContinuation<Void, Never>) {
        let resumeNow = lock.withLock { () -> Bool in
            if resumed { return true }
            self.continuation = continuation
            return false
        }
        if resumeNow { continuation.resume() }
    }

    func resume(timedOut: Bool) {
        let pending = lock.withLock { () -> CheckedContinuation<Void, Never>? in
            guard !resumed else { return nil }
            resumed = true
            self.timedOut = timedOut
            let pending = continuation
            continuation = nil
            return pending
        }
        pending?.resume()
    }
}
