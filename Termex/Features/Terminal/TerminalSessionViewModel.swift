import Foundation
import Observation
import SSHCore
import SwiftData
import TerminalKit

@MainActor @Observable
final class TerminalSessionViewModel {
    typealias AutoResumeReconnectBudget = TerminalSessionEngine.AutoResumeReconnectBudget

    private let engine: TerminalSessionEngine

    /// Toolbar Ctrl and Alt, and the text Force Line Mode holds. It lives with the session, so leaving the
    /// terminal keeps an unsent line, and in memory only, because the line can hold a password.
    var inputModifierState = TerminalInputModifierState()

    init(server: ServerProfile) {
        self.engine = TerminalSessionEngine(server: server)
    }

    init(engine: TerminalSessionEngine) {
        self.engine = engine
    }

    var server: ServerProfile { engine.server }
    var terminalController: TerminalController { engine.terminalController }
    var title: String { engine.title }
    var uploadDestination: UploadDestination { engine.uploadDestination }
    var environmentalStatus: TerminalSessionEngine.EnvironmentalStatus { engine.environmentalStatus }
    var canResumePersistentTmux: Bool { engine.canResumePersistentTmux }
    var isDemoSession: Bool { engine.isDemoSession }
    var establishedSessionKind: EstablishedSessionKind? { engine.establishedSessionKind }
    var connectionIndicator: TerminalConnectionIndicator {
        TerminalConnectionIndicator.resolve(
            isConnected: engine.isConnected,
            lifecycle: engine.lifecycleState,
            sessionBadge: engine.sessionBadge,
            hasError: engine.errorMessage != nil || engine.connectionError != nil,
            kind: engine.establishedSessionKind
        )
    }
    var pendingTmuxFailure: TmuxAttachResult? { engine.pendingTmuxFailure }
    var canRetryWithoutTmux: Bool { engine.canRetryWithoutTmux }
    var canStartNewTmuxSession: Bool { engine.canStartNewTmuxSession }

    var statusText: String? { engine.statusText }
    var lifecycleState: SessionLifecycleState { engine.lifecycleState }
    var connectionPhase: ConnectionPhase { engine.connectionPhase }
    var activeForwards: [ForwardSession] { engine.activeForwards }
    /// Forwards with a confirmed listener; stopped and failed entries stay in `activeForwards`.
    var confirmedForwardCount: Int { ForwardSession.confirmedListenerCount(in: engine.activeForwards) }
    var isConnected: Bool { engine.isConnected }
    var connectionReport: ConnectionReport { engine.connectionReport }
    var sessionBadge: SessionBadge? { engine.sessionBadge }
    var transferConnectionContext: TransferConnectionContext? { engine.transferConnectionContext }
    var viewState: TerminalSessionViewState {
        TerminalSessionViewState(
            statusText: engine.statusText,
            isConnected: engine.isConnected,
            sessionBadge: engine.sessionBadge
        )
    }

    var errorMessage: String? {
        get { engine.errorMessage }
        set { engine.errorMessage = newValue }
    }

    var connectionError: Error? {
        get { engine.connectionError }
        set { engine.connectionError = newValue }
    }

    var forwardError: String? {
        get { engine.forwardError }
        set { engine.forwardError = newValue }
    }

    var passphrasePrompt: PassphrasePrompt? {
        get { engine.passphrasePrompt }
        set { engine.passphrasePrompt = newValue }
    }

    var passphraseEntry: String {
        get { engine.passphraseEntry }
        set { engine.passphraseEntry = newValue }
    }

    var showReconnectPrompt: Bool {
        get { engine.showReconnectPrompt }
        set { engine.showReconnectPrompt = newValue }
    }

    func start(using modelContext: ModelContext) {
        engine.start(using: modelContext)
    }

    func connect(using modelContext: ModelContext) {
        engine.start(using: modelContext)
    }

    func connectWithPassword(_ password: String, using modelContext: ModelContext) {
        engine.connectWithPassword(password, using: modelContext)
    }

    func disconnect() {
        inputModifierState = TerminalInputModifierState()
        engine.disconnect()
    }

    func sceneChanged(_ event: TerminalSessionSceneEvent, using modelContext: ModelContext) {
        engine.sceneChanged(event, using: modelContext)
    }

    func applicationDidEnterBackground() {
        engine.applicationDidEnterBackground()
    }

    func applicationDidBecomeActive(using modelContext: ModelContext) {
        engine.applicationDidBecomeActive(using: modelContext)
    }

    func networkDidRestore(using modelContext: ModelContext) {
        engine.networkDidRestore(using: modelContext)
    }

    func networkPathDidChange() {
        engine.networkPathDidChange()
    }

    func send(_ data: ArraySlice<UInt8>) {
        engine.send(data)
    }

    func shouldForwardTerminalInput(_ data: ArraySlice<UInt8>) -> Bool {
        engine.shouldForwardTerminalInput(data)
    }

    func resize(_ columns: Int, _ rows: Int) {
        engine.resize(columns, rows)
    }

    func sendSnippet(_ command: String) {
        engine.sendSnippet(command)
    }

    func sendSnippetPayload(_ payload: String) {
        let bytes = snippetBytes(for: payload, bracketedPaste: terminalController.isBracketedPasteModeActive)
        engine.send(bytes[bytes.startIndex...])
    }

    @discardableResult
    func startForward(_ forward: SSHForward, source: ForwardSource) async -> ForwardSession? {
        await engine.startForward(forward, source: source)
    }

    @discardableResult
    func retryForward(_ session: ForwardSession) async -> ForwardSession? {
        await engine.retryForward(session)
    }

    func updateForwardStatus() async {
        await engine.updateForwardStatus()
    }

    func stopForward(_ session: ForwardSession) async {
        await engine.stopForward(session)
    }

    func requestReconnect(using modelContext: ModelContext) {
        engine.requestReconnect(using: modelContext)
    }

    func requestStartNewTmuxSession(using modelContext: ModelContext) {
        engine.requestStartNewTmuxSession(using: modelContext)
    }

    func requestReconnectWithoutTmux(using modelContext: ModelContext) {
        engine.requestReconnectWithoutTmux(using: modelContext)
    }

    func recordActivity(at date: Date = Date()) {
        engine.recordActivity(at: date)
    }

    func hasExceededIdleTimeout(_ timeout: TimeInterval, now: Date = Date()) -> Bool {
        engine.hasExceededIdleTimeout(timeout, now: now)
    }

    func submitPassphrase() {
        engine.submitPassphrase()
    }

    func cancelPassphrase() {
        engine.cancelPassphrase()
    }

    func clearPassphraseCache() {
        engine.clearPassphraseCache()
    }
}

extension TerminalSessionViewModel: SnippetDispatchTarget {}

struct TerminalSessionViewState: Equatable {
    var statusText: String?
    var isConnected: Bool
    var sessionBadge: SessionBadge?

    var showsProgress: Bool {
        !isConnected && sessionBadge != .error
    }
}
