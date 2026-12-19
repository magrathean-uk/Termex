import SwiftData
import SwiftUI
import TerminalKit
import UIKit

struct TerminalWorkspaceView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModeManager.self) private var appModeManager
    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    @State private var activeServers: [ServerProfile]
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
        workplaceID: UUID? = nil
    ) {
        _activeServers = State(initialValue: initialServers)
        isWorkplaceBacked = workplaceBacked
        self.workplaceID = workplaceID
    }

    private var maxPanes: Int {
        UIDevice.current.userInterfaceIdiom == .pad ? 4 : 2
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
                    maxPanes: max(1, activeServers.count),
                    topInset: 0
                )

                ZStack {
                    if activeServers.isEmpty {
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
            Color(uiColor: activeServers.isEmpty ? .systemBackground : theme.backgroundColor)
                .ignoresSafeArea()
        }
        .navigationTitle(workspaceTitle)
        .navigationSubtitle(workspaceSubtitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(activeServers.isEmpty ? nil : theme.preferredChromeColorScheme, for: .navigationBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !activeServers.isEmpty {
                    Button("Snippets", systemImage: "text.badge.plus") {
                        snippetFocusedPaneID = focusedPaneID()
                        showingSnippets = true
                    }
                    .accessibilityIdentifier("workspace.snippets")
                }

                Button("Add Session", systemImage: "plus") {
                    if activeServers.count < maxPanes {
                        showingPicker = true
                    } else {
                        selectionError = "Workspace limit reached."
                    }
                }
                .accessibilityIdentifier("workspace.addSessionToolbar")
            }
        }
        .sheet(isPresented: $showingPicker) {
            WorkspaceServerPicker(
                servers: servers,
                activeIDs: Set(activeServers.map { $0.id })
            ) { server in
                guard !activeServers.contains(where: { $0.id == server.id }) else {
                    selectionError = "Server already active."
                    return
                }
                if activeServers.count < maxPanes {
                    activeServers.append(server)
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
            let ids = Set(newValue)
            activeServers.removeAll { !ids.contains($0.id) }
        }
        .onChange(of: activeServers.map { $0.id }) { _, newIDs in
            if !newIDs.isEmpty || isWorkplaceBacked {
                saveCurrentRoute(for: newIDs)
            }
            if !isWorkplaceBacked {
                recentWorkspaceServerIDsRaw = newIDs.map { $0.uuidString }.joined(separator: ",")
            }
        }
        .onAppear {
            // Restore recent session for the free Multi-Terminal workspace
            if !isWorkplaceBacked && activeServers.isEmpty && !recentWorkspaceServerIDsRaw.isEmpty {
                let ids = recentWorkspaceServerIDsRaw
                    .split(separator: ",")
                    .compactMap { UUID(uuidString: String($0)) }
                let restored = ids.compactMap { id in servers.first { $0.id == id } }
                if !restored.isEmpty {
                    activeServers = restored
                }
            }

            if !activeServers.isEmpty || isWorkplaceBacked {
                saveCurrentRoute(for: activeServers.map { $0.id })
            }
        }
    }

    /// Always set (never empty) so the title area keeps one stable layout.
    private var workspaceSubtitle: String {
        if shouldShowDemoBanner {
            return "Demo mode"
        }
        return "\(activeServers.count) of \(maxPanes) sessions"
    }

    private var shouldShowDemoBanner: Bool {
        appModeManager.isDemoMode && !activeServers.isEmpty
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
    }

    private func workspaceSlots(maxPanes: Int) -> [WorkspaceSlot] {
        var slots: [WorkspaceSlot] = []
        for i in 0 ..< min(maxPanes, activeServers.count) {
            let server = i < activeServers.count ? activeServers[i] : nil
            slots.append(WorkspaceSlot(id: i, server: server))
        }
        return slots
    }

    private func remove(_ server: ServerProfile) {
        SessionStore.shared.remove(serverID: server.id)
        if let index = activeServers.firstIndex(where: { $0.id == server.id }) {
            activeServers.remove(at: index)
        }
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
            RootRoutePersistence.save(.workplace(workplaceID))
        } else {
            RootRoutePersistence.save(.workspace(serverIDs))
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
