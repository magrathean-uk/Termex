import SwiftData
import SwiftUI
import TerminalKit
import UIKit
import os

struct TerminalWorkspaceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModeManager.self) private var appModeManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.termexSceneID) private var sceneID
    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    /// Ordered pane ids. A workplace keeps ids whose profile is missing so the layout survives.
    @State private var paneIDs: [UUID]
    @State private var lastFocusedPaneID: UUID?
    @State private var pendingFocusPaneID: UUID?
    @State private var showingPicker = false
    @State private var showingAddServer = false
    @State private var showingSnippets = false
    /// The pane that had keyboard focus when Snippets was tapped. Opening the sheet
    /// takes focus away, so it is captured first and never re-read afterwards.
    @State private var snippetFocusedPaneID: UUID?
    @State private var pendingSnippet: Snippet?
    @State private var snippetToConfirm: Snippet?
    @State private var snippetRecipients: [SnippetRecipient] = []
    @State private var selectionError: String?
    private var theme: TerminalColorScheme {
        AppSettings.shared.terminalColorScheme
    }

    /// Whether this workspace is backed by a saved Workplace (names won't be auto-saved as recent)
    private let isWorkplaceBacked: Bool
    private let workplaceID: UUID?

    @AppStorage("recentWorkspaceServerIDs") private var recentWorkspaceServerIDsRaw: String = ""

    init(
        initialServers: [ServerProfile] = [],
        workplaceBacked: Bool = false,
        workplaceID: UUID? = nil,
        initialMemberIDs: [UUID]? = nil,
        initialFocusedPaneID: UUID? = nil
    ) {
        _paneIDs = State(initialValue: initialMemberIDs ?? initialServers.map(\.id))
        _lastFocusedPaneID = State(initialValue: initialFocusedPaneID)
        _pendingFocusPaneID = State(initialValue: initialFocusedPaneID)
        isWorkplaceBacked = workplaceBacked
        self.workplaceID = workplaceID
    }

    private var maxPanes: Int {
        UIDevice.current.userInterfaceIdiom == .pad ? 4 : 2
    }

    /// Panes whose profile is available, in pane order.
    private var activeServers: [ServerProfile] {
        paneIDs.compactMap { resolveServer($0) }
    }

    /// The query can lag the store at launch, so a miss is confirmed with a fetch
    /// before a member is called unavailable.
    private func resolveServer(_ id: UUID) -> ServerProfile? {
        if let server = servers.first(where: { $0.id == id }) { return server }
        let descriptor = FetchDescriptor<ServerProfile>(predicate: #Predicate { $0.id == id })
        return try? modelContext.fetch(descriptor).first
    }

    private var workspaceTitle: String {
        if activeServers.isEmpty { return "Workspace" }
        return activeServers.map { $0.displayName }.joined(separator: " + ")
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let layout = WorkspaceLayout(
                    size: proxy.size,
                    maxPanes: max(1, paneIDs.count),
                    topInset: 0
                )

                ZStack {
                    if paneIDs.isEmpty {
                        emptyWorkspaceState
                    } else {
                        grid(layout: layout)
                            .padding(layout.padding)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background {
            Color(uiColor: paneIDs.isEmpty ? .systemBackground : theme.backgroundColor)
                .ignoresSafeArea()
        }
        .navigationTitle(workspaceTitle)
        .navigationSubtitle(workspaceSubtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(paneIDs.isEmpty ? nil : theme.preferredChromeColorScheme, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !paneIDs.isEmpty {
                    Button("Snippets", systemImage: "text.badge.plus") {
                        snippetFocusedPaneID = focusedPaneID()
                        showingSnippets = true
                    }
                    .accessibilityIdentifier("workspace.snippets")
                }

                Button("Add Session", systemImage: "plus") {
                    if paneIDs.count < maxPanes {
                        showingPicker = true
                    } else {
                        selectionError = "Workspace limit reached."
                    }
                }
                .accessibilityIdentifier("workspace.addSessionToolbar")
            }
        }
        .focusedSceneValue(\.terminalCommands, commandActions)
        .sheet(isPresented: $showingPicker) {
            WorkspaceServerPicker(
                servers: servers,
                activeIDs: Set(paneIDs)
            ) { server in
                guard !paneIDs.contains(server.id) else {
                    selectionError = "Server already active."
                    return
                }
                if paneIDs.count < maxPanes {
                    paneIDs.append(server.id)
                } else {
                    selectionError = "Workspace limit reached."
                }
            }
        }
        .sheet(isPresented: $showingAddServer) {
            EditServerView(server: nil)
        }
        .sheet(isPresented: $showingSnippets, onDismiss: beginPendingSnippet) {
            SnippetsView { snippet in
                pendingSnippet = snippet
            }
        }
        .sheet(item: $snippetToConfirm) { snippet in
            SnippetFillSheet(
                command: snippet.command,
                insertMode: snippet.insertMode,
                sendMode: snippet.sendMode,
                recipients: snippetRecipients,
                defaultRecipientID: snippetFocusedPaneID
            ) { filled, scope in
                deliverSnippet(
                    command: filled,
                    insertMode: snippet.insertMode,
                    sendMode: snippet.sendMode,
                    scope: scope
                )
            }
        }
        .alert(
            "Workspace",
            isPresented: Binding(
                get: { selectionError != nil },
                set: { if !$0 { selectionError = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(selectionError ?? "Unknown error.")
        }
        .onChange(of: servers.map { $0.id }) { _, newValue in
            // A named workplace keeps a placeholder for a missing member so the layout
            // survives; only the ad hoc workspace drops profiles that were deleted.
            guard !isWorkplaceBacked else { return }
            let ids = Set(newValue)
            paneIDs.removeAll { !ids.contains($0) }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active, !paneIDs.isEmpty || isWorkplaceBacked {
                saveCurrentRoute(for: paneIDs)
            }
        }
        .onChange(of: paneIDs) { _, newIDs in
            if !newIDs.isEmpty || isWorkplaceBacked {
                saveCurrentRoute(for: newIDs)
            }
            if !isWorkplaceBacked {
                recentWorkspaceServerIDsRaw = newIDs.map { $0.uuidString }.joined(separator: ",")
            }
        }
        .onAppear {
            // Restore recent session for the free Multi-Terminal workspace
            if !isWorkplaceBacked && paneIDs.isEmpty && !recentWorkspaceServerIDsRaw.isEmpty {
                let ids = recentWorkspaceServerIDsRaw
                    .split(separator: ",")
                    .compactMap { UUID(uuidString: String($0)) }
                let restored = ids.compactMap { id in servers.first { $0.id == id } }
                if !restored.isEmpty {
                    paneIDs = restored.map(\.id)
                }
            }

            if !paneIDs.isEmpty || isWorkplaceBacked {
                saveCurrentRoute(for: paneIDs)
            }
            applyPendingFocus()
        }
    }

    /// Always set (never empty) so the title area keeps one stable layout.
    private var workspaceSubtitle: String {
        if shouldShowDemoBanner {
            return "Demo mode"
        }
        let missing = paneIDs.count - activeServers.count
        if missing > 0 {
            return "\(paneIDs.count) of \(maxPanes) sessions, \(missing) unavailable"
        }
        return "\(paneIDs.count) of \(maxPanes) sessions"
    }

    private var shouldShowDemoBanner: Bool {
        appModeManager.isDemoMode && !paneIDs.isEmpty
    }

    private func grid(layout: WorkspaceLayout) -> some View {
        let slots = workspaceSlots(maxPanes: layout.maxPanes)

        return LazyVGrid(columns: layout.columns, spacing: layout.spacing) {
            ForEach(slots) { slot in
                if let server = slot.server {
                    TerminalPaneView(server: server) {
                        remove(server)
                    }
                    .id(server.id)
                    .frame(height: layout.cellHeight)
                } else if let missingID = slot.missingID {
                    UnavailablePaneView(
                        canRemoveFromWorkplace: isWorkplaceBacked && workplaceID != nil,
                        onRemove: { removeMissing(missingID) }
                    )
                    .id(missingID)
                    .frame(height: layout.cellHeight)
                } else {
                    AddPaneTile {
                        showingPicker = true
                    }
                    .frame(height: layout.cellHeight)
                }
            }
        }
    }

    private struct WorkspaceSlot: Identifiable {
        let id: Int
        let server: ServerProfile?
        let missingID: UUID?
    }

    private func workspaceSlots(maxPanes: Int) -> [WorkspaceSlot] {
        // Extra members beyond the pane limit stay saved; the subtitle and route keep them.
        var slots: [WorkspaceSlot] = []
        for (i, id) in paneIDs.prefix(maxPanes).enumerated() {
            if let server = resolveServer(id) {
                slots.append(WorkspaceSlot(id: i, server: server, missingID: nil))
            } else {
                slots.append(WorkspaceSlot(id: i, server: nil, missingID: id))
            }
        }
        return slots
    }

    private func remove(_ server: ServerProfile) {
        lastFocusedPaneID = focusedPaneID() ?? lastFocusedPaneID
        SessionStore.shared.remove(serverID: server.id)
        paneIDs = WorkplaceMembers.removing(server.id, from: paneIDs)
    }

    /// Removes an unavailable member from the layout and from the saved workplace.
    private func removeMissing(_ id: UUID) {
        if isWorkplaceBacked, let workplaceID {
            let descriptor = FetchDescriptor<Workplace>(predicate: #Predicate { $0.id == workplaceID })
            if let workplace = try? modelContext.fetch(descriptor).first {
                workplace.serverIDs = WorkplaceMembers.removing(id, from: workplace.serverIDs)
                do {
                    try modelContext.save()
                } catch {
                    Log.general.error("Failed to update workplace: \(error.localizedDescription, privacy: .private)")
                    selectionError = "The workplace could not be updated. Try again."
                    return
                }
            }
        }
        paneIDs = WorkplaceMembers.removing(id, from: paneIDs)
    }

    /// Re-focuses the saved pane once its terminal exists. Focus is best effort.
    private func applyPendingFocus() {
        guard let id = pendingFocusPaneID else { return }
        pendingFocusPaneID = nil
        guard let server = resolveServer(id) else { return }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            SessionStore.shared.viewModel(for: server)?.terminalController.becomeFirstResponder()
        }
    }

    /// Commands for the pane that has keyboard focus when one is chosen. With no single focused pane,
    /// or a sheet up, nothing is offered rather than guessing a target. Search, forwards and
    /// diagnostics belong to the full-screen terminal.
    private var commandActions: TerminalCommandActions {
        let title = "Close Pane"
        guard !showingPicker, !showingAddServer, !showingSnippets, snippetToConfirm == nil else {
            return TerminalCommandActions(closeTitle: title, handlers: [:])
        }
        func focusedPane() -> (ServerProfile, TerminalSessionViewModel)? {
            guard let id = focusedPaneID(),
                  let server = activeServers.first(where: { $0.id == id }),
                  let model = SessionStore.shared.viewModel(for: server) else { return nil }
            return (server, model)
        }
        return TerminalCommandActions(closeTitle: title, handlers: [
            .closeTerminal: { if let (server, _) = focusedPane() { remove(server) } },
            .reconnect: {
                if let (_, model) = focusedPane(), !model.isConnected {
                    model.recoveryActions(using: modelContext).reconnect()
                }
            },
            .clearScreen: { focusedPane()?.1.terminalController.clearScreen() },
            .clearScrollback: { focusedPane()?.1.terminalController.clearScrollback() },
            .resetTerminal: { focusedPane()?.1.terminalController.resetTerminal() }
        ])
    }

    /// The pane whose terminal has keyboard focus, if exactly one does.
    private func focusedPaneID() -> UUID? {
        let focused = activeServers.filter {
            SessionStore.shared.viewModel(for: $0)?.terminalController.isKeyboardFocused == true
        }
        return focused.count == 1 ? focused[0].id : nil
    }

    /// Pane labels; a repeated name gets its pane number so recipients stay distinguishable.
    private func paneLabel(for server: ServerProfile, at index: Int) -> String {
        let duplicated = activeServers.filter { $0.displayName == server.displayName }.count > 1
        return duplicated ? "\(server.displayName) (pane \(index + 1))" : server.displayName
    }

    /// Runs once the snippet list has gone: fixes the recipient list, then asks for confirmation.
    private func beginPendingSnippet() {
        guard let snippet = pendingSnippet else { return }
        pendingSnippet = nil
        TermexTelemetry.feature("snippets")
        let connected = activeServers.enumerated().compactMap { index, server -> SnippetRecipient? in
            guard SessionStore.shared.viewModel(for: server)?.isConnected == true else { return nil }
            return SnippetRecipient(id: server.id, label: paneLabel(for: server, at: index))
        }
        guard !connected.isEmpty else {
            selectionError = "No sessions are connected, so nothing can receive the snippet. Reconnect a pane and try again."
            return
        }
        snippetRecipients = connected
        snippetToConfirm = snippet
    }

    /// Sends to the panes chosen in the sheet. Panes that dropped since the sheet opened are skipped and counted.
    private func deliverSnippet(
        command: String,
        insertMode: SnippetInsertMode,
        sendMode: SnippetSendMode,
        scope: SnippetDeliveryScope
    ) {
        let payload = snippetPayload(command: command, insertMode: insertMode, sendMode: sendMode)
        let ids = snippetRecipientIDs(for: scope, in: snippetRecipients)
        var targets: [SnippetDeliveryTarget] = []
        for id in ids {
            guard let index = activeServers.firstIndex(where: { $0.id == id }),
                  let viewModel = SessionStore.shared.viewModel(for: activeServers[index])
            else {
                let label = snippetRecipients.first { $0.id == id }?.label ?? "A closed pane"
                targets.append(SnippetDeliveryTarget(id: id, label: label, target: ClosedSnippetTarget()))
                continue
            }
            targets.append(SnippetDeliveryTarget(
                id: id,
                label: snippetRecipients.first { $0.id == id }?.label ?? activeServers[index].displayName,
                target: viewModel
            ))
        }
        let report = deliverSnippetPayload(payload, to: targets)
        if scope == .allConnected || !report.isComplete {
            selectionError = report.summary
        }
    }

    private func saveCurrentRoute(for serverIDs: [UUID]) {
        if isWorkplaceBacked, let workplaceID {
            let focus = focusedPaneID() ?? lastFocusedPaneID
            lastFocusedPaneID = WorkplaceMembers.retainedFocus(focus, members: serverIDs)
            RootRoutePersistence.save(.workplace(workplaceID, serverIDs: serverIDs, focusedPaneID: lastFocusedPaneID), scene: sceneID)
        } else {
            RootRoutePersistence.save(.workspace(serverIDs), scene: sceneID)
        }
    }

    private var emptyWorkspaceState: some View {
        ContentUnavailableView {
            Label("No sessions open", systemImage: "terminal")
        } description: {
            if servers.isEmpty {
                Text("Add a server to start a workspace.")
            } else {
                Text("Choose a saved server to start a workspace.")
            }
        } actions: {
            if servers.isEmpty {
                addServerButton.buttonStyle(.borderedProminent)
            } else {
                workspaceActions
            }
        }
    }

    @ViewBuilder
    private var workspaceActions: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))

        layout {
            Button("Add Session", systemImage: "plus") {
                showingPicker = true
            }
            .buttonStyle(.borderedProminent)
            .accessibilityIdentifier("workspace.addSession")

            addServerButton.buttonStyle(.bordered)
        }
    }

    private var addServerButton: some View {
        Button("Add Server", systemImage: "server.rack") {
            showingAddServer = true
        }
    }
}

private struct WorkspaceLayout {
    let columns: [GridItem]
    let spacing: CGFloat
    let padding: CGFloat
    let cellHeight: CGFloat
    let maxPanes: Int

    @MainActor init(size: CGSize, maxPanes: Int, topInset: CGFloat = 0) {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let isLandscape = size.width > size.height
        let columnCount = isPad ? 2 : (isLandscape ? 2 : 1)
        let spacing: CGFloat = 12
        let padding: CGFloat = 12

        let rows = max(1, Int(ceil(Double(maxPanes) / Double(columnCount))))
        let availableHeight = max(
            0,
            size.height - (padding * 2) - topInset - (spacing * CGFloat(rows - 1))
        )
        let cellHeight = max(120, availableHeight / CGFloat(rows))

        columns = Array(repeating: GridItem(.flexible(), spacing: spacing), count: columnCount)
        self.spacing = spacing
        self.padding = padding
        self.cellHeight = cellHeight
        self.maxPanes = maxPanes
    }
}

private struct UnavailablePaneView: View {
    let canRemoveFromWorkplace: Bool
    let onRemove: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Server unavailable", systemImage: "exclamationmark.triangle")
        } description: {
            Text("This server is not in your library, or has not loaded yet. The rest of the workplace is kept.")
        } actions: {
            if canRemoveFromWorkplace {
                Button("Remove from Workplace", role: .destructive, action: onRemove)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("workspace.removeUnavailable")
            }
        }
        .background(.background.secondary)
        .clipShape(.rect(cornerRadius: TermexDesign.Radius.card, style: .continuous))
    }
}

private struct AddPaneTile: View {
    let action: () -> Void
    private var theme: TerminalColorScheme {
        AppSettings.shared.terminalColorScheme
    }

    var body: some View {
        Button(action: action) {
            Label("Add Session", systemImage: "plus")
                .font(TermexDesign.Typography.rowTitle)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: TermexDesign.Radius.card))
        .tint(Color(uiColor: theme.chromeForegroundColor))
        .accessibilityIdentifier("workspace.addSession")
    }
}

private struct WorkspaceServerPicker: View {
    @Environment(\.dismiss) private var dismiss
    let servers: [ServerProfile]
    let activeIDs: Set<UUID>
    let onSelect: (ServerProfile) -> Void

    var body: some View {
        NavigationStack {
            List(servers) { server in
                Button {
                    onSelect(server)
                    dismiss()
                } label: {
                    TermexRowLabel(server.displayName, subtitle: "\(server.username)@\(server.hostname):\(server.port)")
                }
                .disabled(activeIDs.contains(server.id))
                .accessibilityIdentifier("workspace.server.\(server.displayName)")
            }
            .navigationTitle("Add Session")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}

/// Stands in for a pane that left the workspace after the sheet opened.
private final class ClosedSnippetTarget: SnippetDispatchTarget {
    var isConnected: Bool { false }
    func sendSnippetPayload(_ payload: String) {}
}
