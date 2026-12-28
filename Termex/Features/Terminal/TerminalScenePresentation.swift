import SwiftData
import SwiftUI
import UIKit

// MARK: - Scene identity

private struct TermexSceneIDKey: EnvironmentKey {
    static let defaultValue = "default"
}

extension EnvironmentValues {
    /// Identifies the window (scene) a view lives in. Terminal surface ownership and
    /// saved routes are keyed by it.
    var termexSceneID: String {
        get { self[TermexSceneIDKey.self] }
        set { self[TermexSceneIDKey.self] = newValue }
    }
}

private struct TerminalPaneIsShownKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    /// False for a pane that stays alive behind the one in front. Its terminal goes on, but need not draw.
    var terminalPaneIsShown: Bool {
        get { self[TerminalPaneIsShownKey.self] }
        set { self[TerminalPaneIsShownKey.self] = newValue }
    }
}

/// Reports the system session behind the window this view is in, so another window
/// can ask the system to bring it forward.
struct SceneSessionReader: UIViewRepresentable {
    let onResolve: (String) -> Void

    func makeUIView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.isUserInteractionEnabled = false
        view.onResolve = onResolve
        return view
    }

    func updateUIView(_ uiView: ReaderView, context: Context) {
        uiView.onResolve = onResolve
        uiView.report()
    }

    final class ReaderView: UIView {
        var onResolve: ((String) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            report()
        }

        func report() {
            guard let identifier = window?.windowScene?.session.persistentIdentifier else { return }
            onResolve?(identifier)
        }
    }
}

// MARK: - Surface gate

/// Renders a terminal surface only in the window that owns it. A second window
/// never takes the view silently: it is offered the other window or an explicit move.
/// Creates the session when it appears, never while it draws, and hands the current one to the content.
/// Once that session has ended, its model is spent; a new one needs the user's Connect.
struct TerminalSurfaceGate<Content: View>: View {
    let server: ServerProfile
    /// Kept apart from `server`, which another window may delete.
    private let serverID: UUID
    var compact = false
    let onBackToLibrary: () -> Void
    let content: (TerminalSessionViewModel) -> Content

    @Environment(\.termexSceneID) private var sceneID
    @Environment(\.modelContext) private var modelContext
    @State private var endCountAtStart: Int?
    /// Refused at the session limit: no model exists, so nothing can connect.
    @State private var isRefused = false
    @State private var showOtherWindowFailed = false
    private let store: SessionStore

    init(
        server: ServerProfile,
        compact: Bool = false,
        store: SessionStore = .shared,
        onBackToLibrary: @escaping () -> Void,
        @ViewBuilder content: @escaping (TerminalSessionViewModel) -> Content
    ) {
        self.server = server
        self.serverID = server.id
        self.compact = compact
        self.store = store
        self.onBackToLibrary = onBackToLibrary
        self.content = content
    }

    var body: some View {
        let owner = store.ownerScene(of: serverID)
        Group {
            if sessionEnded {
                TerminalSessionEndedView(
                    compact: compact,
                    onConnect: serverStillExists ? { connectAgain() } : nil,
                    onBackToLibrary: onBackToLibrary
                )
            } else if isRefused {
                SessionLimitView(
                    serverName: server.displayName,
                    compact: compact,
                    onBackToLibrary: onBackToLibrary,
                    onRetry: openTerminal
                )
            } else if owner == sceneID, let viewModel = store.existingViewModel(for: serverID) {
                content(viewModel)
            } else if let owner, owner != sceneID {
                TerminalShownElsewhereView(
                    serverName: server.displayName,
                    compact: compact,
                    canShowOtherWindow: store.sceneSessionIdentifier(presenting: serverID) != nil,
                    onShowOtherWindow: showOtherWindow,
                    onMoveHere: moveHere,
                    onBackToLibrary: onBackToLibrary
                )
                .alert("Could Not Show the Other Window", isPresented: $showOtherWindowFailed) {
                    Button("Move Here", action: moveHere)
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("You can use the terminal in this window instead.")
                }
            } else {
                // Not yet claimed: nothing is rendered that could take a surface.
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear {
            if endCountAtStart == nil { endCountAtStart = store.sessionEndCount(for: serverID) }
            openIfNotEnded()
        }
        .onChange(of: owner) { _, newOwner in
            if newOwner == nil { openIfNotEnded() }
        }
        .onDisappear {
            store.releaseSurface(for: serverID, scene: sceneID)
        }
    }

    private var sessionEnded: Bool {
        guard let endCountAtStart else { return false }
        return store.sessionEndCount(for: serverID) != endCountAtStart
    }

    /// False after the server was deleted, and for a one-off session, which was never saved.
    private var serverStillExists: Bool {
        let id = serverID
        let descriptor = FetchDescriptor<ServerProfile>(predicate: #Predicate { $0.id == id })
        return ((try? modelContext.fetchCount(descriptor)) ?? 0) > 0
    }

    private func openIfNotEnded() {
        guard !sessionEnded else { return }
        openTerminal()
    }

    /// Takes the terminal unless another window shows it, and creates its session when there is none.
    private func openTerminal() {
        let owner = store.ownerScene(of: serverID)
        let isFree = owner == nil || owner == sceneID
        let refused = isFree && store.viewModel(for: server) == nil
        isRefused = refused
        guard isFree, !refused,
              store.claimSurface(for: serverID, scene: sceneID, using: modelContext) == .granted else { return }
        if !compact { store.noteShownAlone(serverID) }
    }

    private func connectAgain() {
        guard serverStillExists else {
            onBackToLibrary()
            return
        }
        endCountAtStart = store.sessionEndCount(for: serverID)
        openTerminal()
    }

    private func moveHere() {
        store.moveSurface(for: serverID, to: sceneID, using: modelContext)
        if !compact { store.noteShownAlone(serverID) }
    }

    private func showOtherWindow() {
        guard let identifier = store.sceneSessionIdentifier(presenting: serverID),
              let session = UIApplication.shared.openSessions.first(where: { $0.persistentIdentifier == identifier })
        else {
            showOtherWindowFailed = true
            return
        }
        let failed = $showOtherWindowFailed
        UIApplication.shared.activateSceneSession(
            for: UISceneSessionActivationRequest(session: session, userActivity: nil, options: nil),
            errorHandler: { @Sendable _ in
                Task { @MainActor in failed.wrappedValue = true }
            }
        )
    }
}

struct TerminalShownElsewhereView: View {
    let serverName: String
    var compact = false
    let canShowOtherWindow: Bool
    let onShowOtherWindow: () -> Void
    let onMoveHere: () -> Void
    let onBackToLibrary: () -> Void

    var body: some View {
        if compact {
            VStack(spacing: 8) {
                Text("\(serverName) is open in another window.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                actions
                    .controlSize(.small)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("Open in Another Window", systemImage: "macwindow.on.rectangle")
            } description: {
                Text("\(serverName) is already shown in another window. The session is still running there.")
            } actions: {
                actions
            }
            .accessibilityIdentifier("terminal.shownElsewhere")
        }
    }

    @ViewBuilder
    private var actions: some View {
        HStack {
            if canShowOtherWindow {
                Button("Show in Other Window", action: onShowOtherWindow)
                    .accessibilityIdentifier("terminal.showInOtherWindow")
            }
            Button("Move Here", action: onMoveHere)
                .accessibilityIdentifier("terminal.moveHere")
            Button("Back to Library", action: onBackToLibrary)
                .accessibilityIdentifier("terminal.backToLibrary")
        }
        .buttonStyle(.bordered)
    }
}

/// Shown when the session was ended elsewhere, for example with Disconnect in another window.
/// Connecting again is left to the user.
struct TerminalSessionEndedView: View {
    var compact = false
    /// Nil when there is no saved server to connect to any more.
    let onConnect: (() -> Void)?
    let onBackToLibrary: () -> Void

    var body: some View {
        if compact {
            VStack(spacing: 8) {
                Text("This session was disconnected.")
                    .font(.footnote)
                    .multilineTextAlignment(.center)
                HStack { actions }
                    .controlSize(.small)
            }
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("Session Ended", systemImage: "rectangle.slash")
            } description: {
                Text("This session was disconnected.")
            } actions: {
                actions
            }
            .accessibilityIdentifier("terminal.sessionEnded")
        }
    }

    @ViewBuilder
    private var actions: some View {
        if let onConnect {
            Button("Connect", action: onConnect)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("terminal.connectAgain")
        }
        Button("Back to Library", action: onBackToLibrary)
            .buttonStyle(.bordered)
            .accessibilityIdentifier("terminal.backToLibrary")
    }
}

// MARK: - Session limit

/// Shown instead of a terminal when the session limit is reached. No connection is
/// started; the existing sessions are listed so the user can return to one or free a slot.
struct SessionLimitView: View {
    let serverName: String
    var compact = false
    let onBackToLibrary: () -> Void
    let onRetry: () -> Void

    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    private var store: SessionStore = .shared
    @State private var showingSessions = false
    @State private var disconnectQuestion: DisconnectQuestion?

    init(
        serverName: String,
        compact: Bool = false,
        onBackToLibrary: @escaping () -> Void,
        onRetry: @escaping () -> Void
    ) {
        self.serverName = serverName
        self.compact = compact
        self.onBackToLibrary = onBackToLibrary
        self.onRetry = onRetry
    }

    private var message: String {
        "Termex keeps up to \(SessionStore.maxSessions) sessions. \(serverName) was not connected. Disconnect a session to make room."
    }

    var body: some View {
        Group {
            if compact {
                VStack(spacing: 8) {
                    Text(message)
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                    HStack {
                        Button("Sessions") { showingSessions = true }
                        Button("Try Again", action: onRetry)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    Section {
                        Text(message)
                    }
                    sessionsSection(openable: true)
                    Section {
                        Button("Try Again", action: onRetry)
                        Button("Back to Library", action: onBackToLibrary)
                            .accessibilityIdentifier("terminal.backToLibrary")
                    }
                }
                .disconnectConfirmation(for: $disconnectQuestion, action: confirmDisconnect)
                .navigationTitle("Session Limit Reached")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .accessibilityIdentifier("terminal.sessionLimit")
        .sheet(isPresented: $showingSessions) {
            NavigationStack {
                List { sessionsSection(openable: false) }
                    .disconnectConfirmation(for: $disconnectQuestion, action: confirmDisconnect)
                    .navigationTitle("Sessions")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showingSessions = false }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func sessionsSection(openable: Bool) -> some View {
        // A one-off connection has no saved server, but it takes a place too.
        let sessions = store.sessionServerIDs.compactMap { id in
            servers.first { $0.id == id } ?? store.existingViewModel(for: id)?.server
        }
        Section("Existing Sessions") {
            if sessions.isEmpty {
                Text("No sessions are listed.")
            }
            ForEach(sessions) { server in
                if openable {
                    NavigationLink {
                        TerminalScreen(server: server)
                    } label: {
                        sessionLabel(server)
                    }
                    .swipeActions(edge: .trailing) { disconnectButton(server) }
                } else {
                    HStack {
                        sessionLabel(server)
                        Spacer()
                        disconnectButton(server)
                    }
                }
            }
        }
    }

    private func sessionLabel(_ server: ServerProfile) -> some View {
        VStack(alignment: .leading) {
            Text(server.displayName)
            Text(store.isConnected(serverID: server.id) ? "Connected" : "Not connected")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func disconnectButton(_ server: ServerProfile) -> some View {
        SessionListDisconnectButton(server: server, store: store, question: $disconnectQuestion)
    }

    private func confirmDisconnect(_ question: DisconnectQuestion) {
        store.confirmDisconnect(question) { store.remove(serverID: question.serverID) }
    }
}

/// Disconnect in a row of the session list. The list shows the question.
struct SessionListDisconnectButton: View {
    let server: ServerProfile
    let store: SessionStore
    @Binding var question: DisconnectQuestion?

    var body: some View {
        // Without the destructive role: a swipe would take the row away before the user has answered.
        Button("Disconnect", action: disconnect)
            .tint(.red)
            .accessibilityLabel("Disconnect \(server.displayName)")
    }

    /// Closes SSH; a persistent tmux session keeps running on the server.
    func disconnect() {
        question = store.requestDisconnect(of: server.id) { store.remove(serverID: server.id) }
    }
}
