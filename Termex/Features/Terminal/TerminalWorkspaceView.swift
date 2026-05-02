import SwiftData
import SwiftUI
import UIKit

struct TerminalWorkspaceView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(SubscriptionManager.self) private var subscriptionManager
    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    @State private var activeServers: [ServerProfile]
    @State private var showingPicker = false
    @State private var showingAddServer = false
    @State private var showingSnippets = false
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
        GeometryReader { proxy in
            let layout = WorkspaceLayout(
                size: proxy.size,
                maxPanes: maxPanes,
                topInset: shouldShowDemoBanner ? 40 : 0
            )

            ZStack {
                if servers.isEmpty {
                    emptyState
                } else {
                    VStack(spacing: 8) {
                        if shouldShowDemoBanner {
                            demoModeBanner
                        }
                        grid(layout: layout)
                    }
                    .padding(layout.padding)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: theme.backgroundColor))
        }
        .navigationTitle(workspaceTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(Color(uiColor: theme.chromeBackgroundColor), for: .navigationBar)
        .toolbarColorScheme(theme.preferredChromeColorScheme, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingSnippets = true
                } label: {
                    Image(systemName: "text.badge.plus")
                }
                .disabled(activeServers.isEmpty)
                .accessibilityIdentifier("workspace.snippets")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    if activeServers.count < maxPanes {
                        showingPicker = true
                    } else {
                        selectionError = "Workspace limit reached."
                    }
                } label: {
                    Image(systemName: "plus")
                }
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
        .sheet(isPresented: $showingSnippets) {
            SnippetsView { snippet in
                let sent = runSnippetInAllActivePanes(
                    command: snippet.command,
                    targets: activeSnippetTargets(),
                    insertMode: snippet.insertMode,
                    sendMode: snippet.sendMode
                )
                if sent == 0 {
                    selectionError = "No active panes are connected."
                }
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

    private var shouldShowDemoBanner: Bool {
        subscriptionManager.isDemoMode && !activeServers.isEmpty
    }

    private var demoModeBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles")
                .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                .foregroundStyle(.yellow)
            Text("Demo mode active. Live SSH connections are disabled.")
                .font(TermexDesign.Typography.badge)
                .foregroundStyle(Color(uiColor: theme.chromeForegroundColor).opacity(0.9))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(uiColor: theme.chromeElevatedColor))
        .clipShape(RoundedRectangle(cornerRadius: TermexDesign.Radius.control))
        .overlay(
            RoundedRectangle(cornerRadius: TermexDesign.Radius.control)
                .stroke(Color(uiColor: theme.chromeBorderColor), lineWidth: 1)
        )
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
        for i in 0 ..< maxPanes {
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

    private func activeSnippetTargets() -> [any SnippetDispatchTarget] {
        activeServers.compactMap { SessionStore.shared.viewModel(for: $0) }
    }

    private func saveCurrentRoute(for serverIDs: [UUID]) {
        if isWorkplaceBacked, let workplaceID {
            RootRoutePersistence.save(.workplace(workplaceID))
        } else {
            RootRoutePersistence.save(.workspace(serverIDs))
        }
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.split.2x2")
                .font(.system(size: TermexDesign.Icon.emptyState, weight: .semibold))
                .foregroundStyle(Color(uiColor: theme.chromeForegroundColor).opacity(0.8))
            Text("No servers yet")
                .font(.headline)
                .foregroundStyle(Color(uiColor: theme.chromeForegroundColor))
            Text("Add a server to start a workspace.")
                .font(.subheadline)
                .foregroundStyle(Color(uiColor: theme.chromeSecondaryColor))
            Button("Add Server") {
                showingAddServer = true
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .frame(maxWidth: 320)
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
            VStack(spacing: 8) {
                Image(systemName: "plus.circle.fill")
                    .font(.system(size: TermexDesign.Icon.feature, weight: .semibold))
                Text("Add Session")
                    .font(TermexDesign.Typography.badge)
            }
            .foregroundStyle(Color(uiColor: theme.chromeForegroundColor).opacity(0.9))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(uiColor: theme.chromeElevatedColor))
            .clipShape(RoundedRectangle(cornerRadius: TermexDesign.Radius.card))
            .overlay(
                RoundedRectangle(cornerRadius: TermexDesign.Radius.card)
                    .stroke(
                        Color(uiColor: theme.chromeBorderColor), style: StrokeStyle(lineWidth: 1, dash: [6, 4])
                    )
            )
        }
        .buttonStyle(.plain)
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
