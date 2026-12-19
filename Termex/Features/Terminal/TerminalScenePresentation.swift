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
struct TerminalSurfaceGate<Content: View>: View {
    let server: ServerProfile
    var compact = false
    let onBackToLibrary: () -> Void
    let content: () -> Content

    @Environment(\.termexSceneID) private var sceneID
    private var store: SessionStore = .shared

    init(
        server: ServerProfile,
        compact: Bool = false,
        onBackToLibrary: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.server = server
        self.compact = compact
        self.onBackToLibrary = onBackToLibrary
        self.content = content
    }

    var body: some View {
        let owner = store.ownerScene(of: server.id)
        Group {
            if owner == sceneID {
                content()
            } else if owner != nil {
                TerminalShownElsewhereView(
                    serverName: server.displayName,
                    compact: compact,
                    canShowOtherWindow: store.sceneSessionIdentifier(presenting: server.id) != nil,
                    onShowOtherWindow: showOtherWindow,
                    onMoveHere: { store.moveSurface(for: server.id, to: sceneID) },
                    onBackToLibrary: onBackToLibrary
                )
            } else {
                // Not yet claimed: nothing is rendered that could take a surface.
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { claimIfFree() }
        .onChange(of: owner) { _, newOwner in
            if newOwner == nil { claimIfFree() }
        }
        .onDisappear {
            store.releaseSurface(for: server.id, scene: sceneID)
        }
    }

    private func claimIfFree() {
        _ = store.claimSurface(for: server.id, scene: sceneID)
    }

    private func showOtherWindow() {
        guard let identifier = store.sceneSessionIdentifier(presenting: server.id),
              let session = UIApplication.shared.openSessions.first(where: { $0.persistentIdentifier == identifier })
        else { return }
        UIApplication.shared.requestSceneSessionActivation(session, userActivity: nil, options: nil, errorHandler: nil)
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
                .navigationTitle("Session Limit Reached")
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .accessibilityIdentifier("terminal.sessionLimit")
        .sheet(isPresented: $showingSessions) {
            NavigationStack {
                List { sessionsSection(openable: false) }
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
        let sessions = store.sessionServerIDs.compactMap { id in servers.first { $0.id == id } }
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
        Button("Disconnect", role: .destructive) {
            // Closes SSH; a persistent tmux session keeps running on the server.
            store.remove(serverID: server.id)
        }
    }
}
