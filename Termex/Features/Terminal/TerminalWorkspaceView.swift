import GameController
import SSHCore
import SwiftData
import SwiftUI
import TerminalKit
import UIKit
import os

struct TerminalWorkspaceView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(AppModeManager.self) private var appModeManager
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.termexSceneID) private var sceneID
    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    /// Ordered pane ids. A workplace keeps ids whose profile is missing so the layout survives.
    @State private var paneIDs: [UUID]
    /// Named workplace only: panes added in this window that the saved workplace does not list.
    @State private var temporaryPaneIDs: [UUID]
    /// Named workplace only: listed members whose pane was closed in this window.
    @State private var closedPaneIDs: [UUID]
    @State private var lastFocusedPaneID: UUID?
    /// The restored pane that still waits for the keyboard.
    @State private var pendingFocusPaneID: UUID?
    @State private var focusRequest = WorkspaceFocusRequest()
    /// A member that must be among the shown panes when there are more members than panes.
    @State private var promotedPaneID: UUID?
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
    /// The session that Close Pane was chosen for, while the user is asked. Focus may move meanwhile.
    @State private var disconnectQuestion: DisconnectQuestion?
    /// Window size measured without the keyboard inset, so the keyboard never changes the arrangement.
    @State private var stableSize: CGSize = .zero
    @State private var hardwareKeyboardConnected = GCKeyboard.coalesced != nil
    @AppStorage(ExtraKeyLayout.collapsedDefaultsKey) private var accessoryCollapsed = false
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
        initialFocusedPaneID: UUID? = nil,
        initialTemporaryIDs: [UUID] = [],
        initialClosedIDs: [UUID] = []
    ) {
        let memberIDs = initialMemberIDs ?? initialServers.map(\.id)
        _paneIDs = State(initialValue: memberIDs)
        _temporaryPaneIDs = State(initialValue: initialTemporaryIDs)
        _closedPaneIDs = State(initialValue: initialClosedIDs)
        // Of restored sessions, the one opened last is the one the user expects to see.
        let restoresTooMany = !workplaceBacked && memberIDs.count > Self.maxPanes
        _promotedPaneID = State(
            initialValue: initialFocusedPaneID ?? (restoresTooMany ? SessionResumeStore.load()?.primaryServerID : nil)
        )
        _lastFocusedPaneID = State(initialValue: initialFocusedPaneID)
        _pendingFocusPaneID = State(initialValue: initialFocusedPaneID)
        isWorkplaceBacked = workplaceBacked
        self.workplaceID = workplaceID
    }

    private static var maxPanes: Int {
        UIDevice.current.userInterfaceIdiom == .pad ? 4 : 2
    }

    private var maxPanes: Int { Self.maxPanes }

    /// Members that have a pane. The others stay in `paneIDs`, so the route keeps them, and in a menu.
    private var shownPaneIDs: [UUID] {
        WorkspacePaneLimit.shown(members: paneIDs, preferred: promotedPaneID, limit: maxPanes)
    }

    private var hiddenPaneIDs: [UUID] {
        guard paneIDs.count > maxPanes else { return [] }
        let shown = shownPaneIDs
        return paneIDs.filter { !shown.contains($0) }
    }

    /// The name of a member in a menu. An unavailable one is listed too, so that it can be removed.
    private func menuTitle(for id: UUID) -> String {
        resolveServer(id)?.displayName ?? "Unavailable Server"
    }

    private func existingViewModel(for id: UUID) -> TerminalSessionViewModel? {
        SessionStore.shared.existingViewModel(for: id)
    }

    /// Members whose profile is available, in pane order.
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

    /// The saved record behind a named workplace.
    private var savedWorkplace: Workplace? {
        guard isWorkplaceBacked, let workplaceID else { return nil }
        return try? MissingMemberRemoval.savedWorkplace(workplaceID, in: modelContext)
    }

    /// The workplace name, or a plain title for the ad hoc workspace. Hosts are named in each pane header.
    private var workspaceTitle: String {
        if let name = savedWorkplace?.name, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return name
        }
        return "Workspace"
    }

    private var trayVisible: Bool {
        ExtraKeyLayout.isAccessoryVisible(collapsed: accessoryCollapsed, hardwareKeyboardConnected: hardwareKeyboardConnected)
    }

    private var visiblePaneCount: Int { min(paneIDs.count, maxPanes) }

    /// Space the panes could use with no keyboard: the measured window less the tray.
    private func decisionSize(actual: CGSize) -> CGSize {
        guard stableSize != .zero else { return actual }
        let tray = trayVisible && !paneIDs.isEmpty ? ExtraKeyLayout.nominalAccessoryHeight : 0
        return CGSize(width: stableSize.width, height: max(0, stableSize.height - tray))
    }

    private func layoutPlan(actual: CGSize) -> WorkspaceLayoutPlan {
        WorkspaceLayoutPlan.make(
            size: actual,
            decisionSize: decisionSize(actual: actual),
            paneCount: visiblePaneCount,
            minimumWidth: WorkspaceLayoutPlan.minimumWidth(fontSize: CGFloat(AppSettings.shared.terminalFontSize))
        )
    }

    private var visibleServers: [ServerProfile] {
        shownPaneIDs.compactMap { resolveServer($0) }
    }

    /// Panes that can take keystrokes in this window, in order.
    private var reachableServers: [ServerProfile] {
        let servers = visibleServers
        let reachable = WorkspaceFocusTarget.reachable(servers.map(\.id), scene: sceneID) {
            SessionStore.shared.ownerScene(of: $0)
        }
        return servers.filter { reachable.contains($0.id) }
    }

    /// The pane in front when only one fits. It can be one that is open in another window, so that the
    /// user reaches its "Move Here", or an unavailable one that the user chose.
    private var frontPaneID: UUID? {
        WorkspaceFocusTarget.front(
            keyboardFocused: focusedPaneID(),
            lastFocused: lastFocusedPaneID,
            members: shownPaneIDs,
            available: visibleServers.map(\.id)
        )
    }

    /// The pane that receives tray keys and shows the focus rule. Set by keyboard focus only.
    private var trayTargetID: UUID? {
        let reachable = reachableServers.map(\.id)
        if switcherIsNeeded {
            return frontPaneID.flatMap { reachable.contains($0) ? $0 : nil }
        }
        return WorkspaceFocusTarget.resolve(
            keyboardFocused: focusedPaneID(),
            lastFocused: lastFocusedPaneID,
            members: reachable
        )
    }

    private var switcherIsNeeded: Bool {
        stableSize != .zero && shownPaneIDs.count > 1
            && layoutPlan(actual: stableSize).isFocusedPresentation
    }

    // The parts of `body`, from the inside out. As one chain it is too long for the compiler to type-check.
    private var workspaceSurface: some View {
        VStack(spacing: 0) {
            GeometryReader { proxy in
                let plan = layoutPlan(actual: proxy.size)

                ZStack(alignment: .topLeading) {
                    if paneIDs.isEmpty {
                        emptyWorkspaceState
                            .frame(width: proxy.size.width, height: proxy.size.height)
                    } else {
                        panes(plan: plan)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }

            if !paneIDs.isEmpty, trayVisible, let id = trayTargetID,
               let viewModel = existingViewModel(for: id) {
                sharedTray(for: viewModel)
            }
        }
        .background {
            // Ignoring only the keyboard inset gives the window size the keyboard cannot change.
            Color.clear
                .ignoresSafeArea(.keyboard)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { stableSize = $0 }
        }
        .background {
            Color(uiColor: paneIDs.isEmpty ? .systemBackground : theme.backgroundColor)
                .ignoresSafeArea()
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidConnect)) { _ in
            hardwareKeyboardConnected = GCKeyboard.coalesced != nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .GCKeyboardDidDisconnect)) { _ in
            hardwareKeyboardConnected = GCKeyboard.coalesced != nil
        }
        .onChange(of: focusedPaneID()) { _, newValue in
            // Keyboard focus is the only thing that moves the target; hovering does not.
            if let newValue {
                lastFocusedPaneID = newValue
                if newValue != focusRequest.holder { cancelFocusRequests() }
            }
        }
        .onChange(of: reachableServers.map(\.id)) { _, reachable in
            if let target = focusRequest.target, !reachable.contains(target) { cancelFocusRequests() }
        }
        .onChange(of: terminalsAreInUse, initial: true) { _, inUse in
            if inUse {
                applyPendingFocus()
            } else {
                // A restored pane keeps its place and asks again once the window is active and unlocked.
                focusRequest.cancel()
            }
        }
        .onDisappear { cancelFocusRequests() }
    }

    private var workspaceWithToolbar: some View {
        workspaceSurface
            .navigationTitle(workspaceTitle)
            .navigationSubtitle(workspaceSubtitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(paneIDs.isEmpty ? nil : theme.preferredChromeColorScheme, for: .navigationBar)
            .toolbar {
                if switcherIsNeeded {
                    ToolbarItem(placement: .principal) {
                        paneSwitcher
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    let hidden = hiddenPaneIDs
                    if !hidden.isEmpty {
                        Menu("Other Sessions", systemImage: "rectangle.stack") {
                            ForEach(hidden, id: \.self) { id in
                                Button(menuTitle(for: id)) {
                                    cancelFocusRequests()
                                    promotedPaneID = id
                                    lastFocusedPaneID = id
                                }
                            }
                        }
                        .accessibilityIdentifier("workspace.otherSessions")
                    }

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
    }

    private var workspaceWithSheets: some View {
        workspaceWithToolbar
            .focusedSceneValue(\.terminalCommands, commandActions)
            .sheet(isPresented: $showingPicker) {
                WorkspaceServerPicker(
                    servers: servers,
                    activeIDs: Set(paneIDs),
                    addsTemporarily: isWorkplaceBacked
                ) { server in
                    guard !paneIDs.contains(server.id) else {
                        selectionError = "Server already active."
                        return
                    }
                    if paneIDs.count < maxPanes {
                        add(server)
                    } else {
                        selectionError = "Workspace limit reached."
                    }
                }
            }
            .sheet(isPresented: $showingAddServer) {
                EditServerView(server: nil)
            }
            .sheet(isPresented: $showingSnippets, onDismiss: beginPendingSnippet) {
                NavigationStack {
                    SnippetsView { snippet in
                        pendingSnippet = snippet
                    }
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
                        scope: scope,
                        recipients: snippetRecipients
                    )
                }
            }
    }

    var body: some View {
        workspaceWithSheets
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
            .disconnectConfirmation(for: $disconnectQuestion) { question in
                SessionStore.shared.confirmDisconnect(question) {
                    if let server = resolveServer(question.serverID) { remove(server) }
                }
            }
            .onChange(of: servers.map { $0.id }) { _, _ in
                // A named workplace keeps a placeholder for a missing member so the layout
                // survives; only the ad hoc workspace drops profiles that were deleted.
                guard !isWorkplaceBacked else { return }
                paneIDs.removeAll { resolveServer($0) == nil }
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
                    let restored = ids.compactMap { resolveServer($0) }
                    if !restored.isEmpty {
                        paneIDs = restored.map(\.id)
                    }
                }

                if !paneIDs.isEmpty || isWorkplaceBacked {
                    saveCurrentRoute(for: paneIDs)
                }
            }
    }

    /// Always set (never empty) so the title area keeps one stable layout.
    private var workspaceSubtitle: String {
        if shouldShowDemoBanner {
            return "Demo mode"
        }
        return WorkspacePaneLimit.summary(
            members: paneIDs.count,
            unavailable: paneIDs.count - activeServers.count,
            limit: maxPanes
        )
    }

    private var shouldShowDemoBanner: Bool {
        appModeManager.isDemoMode && !paneIDs.isEmpty
    }

    @ViewBuilder
    private func panes(plan: WorkspaceLayoutPlan) -> some View {
        let slots = workspaceSlots()
        let targetID = trayTargetID
        let frontID = frontPaneID
        let shownIndex = slots.first { $0.id == frontID }?.index ?? 0
        let showsRule = slots.count > 1 && !plan.isFocusedPresentation

        ForEach(slots) { slot in
            let frame = plan.frames.indices.contains(slot.index) ? plan.frames[slot.index] : .zero
            let isShown = !plan.isFocusedPresentation || slot.index == shownIndex

            Group {
                if let server = slot.server {
                    TerminalPaneView(
                        server: server,
                        isShown: isShown,
                        onAddToWorkplace: temporaryPaneIDs.contains(server.id) ? { addToWorkplace(server) } : nil,
                        onShortcutSnippet: { runShortcutSnippet($0, on: server) },
                        onClose: { remove(server) }
                    )
                    .id(server.id)
                    .overlay {
                        if showsRule && server.id == targetID {
                            RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .allowsHitTesting(false)
                        }
                    }
                } else if let missingID = slot.missingID {
                    UnavailablePaneView(
                        canRemoveFromWorkplace: isWorkplaceBacked && workplaceID != nil,
                        onRemove: { removeMissing(missingID) }
                    )
                    .id(missingID)
                }
            }
            .frame(width: frame.width, height: frame.height)
            .offset(x: frame.minX, y: frame.minY)
            // Panes out of view stay alive, so output and connection state are kept.
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
        }
    }

    /// The one accessory tray, bound to the focused pane. It shares the pane's input, so its keys, the armed
    /// modifiers and the held line are the ones the terminal uses.
    private func sharedTray(for viewModel: TerminalSessionViewModel) -> some View {
        let input = viewModel.input
        return ExtraKeysView(
            ctrlMode: input.state.ctrlMode,
            altMode: input.state.altMode,
            lineMode: input.lineModeStatus,
            onHideKeyboard: {
                cancelFocusRequests()
                viewModel.terminalController.resignFirstResponder()
            }
        ) { key, lock in
            input.handleKey(key, lock: lock)
        }
        .id(viewModel.server.id)
    }

    /// Chooses the visible pane when the window is too small for side-by-side terminals.
    private var paneSwitcher: some View {
        Picker("Pane", selection: Binding<UUID?>(
            // A pane that waits for the keyboard counts as chosen, so that choosing the old one again is a change.
            get: { focusRequest.target ?? frontPaneID },
            set: { newID in
                if let newID { bringToFront(newID) }
            }
        )) {
            ForEach(shownPaneIDs, id: \.self) { id in
                Text(menuTitle(for: id)).tag(UUID?.some(id))
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("workspace.paneSwitcher")
    }

    /// Chooses the pane in front. The keyboard goes with it, or goes down where the new pane has no use for it:
    /// the pane that has the keyboard always stays in front.
    private func bringToFront(_ id: UUID) {
        cancelFocusRequests()
        let keyboardPaneID = focusedPaneID()
        lastFocusedPaneID = id
        guard let keyboardPaneID, keyboardPaneID != id else { return }
        guard reachableServers.contains(where: { $0.id == id }) else {
            existingViewModel(for: keyboardPaneID)?.terminalController.resignFirstResponder()
            return
        }
        requestKeyboard(for: id, after: .milliseconds(200), from: keyboardPaneID)
    }

    /// Gives a pane the keyboard after a delay, unless the user does something else first.
    private func requestKeyboard(for id: UUID, after delay: Duration, from holder: UUID?) {
        focusRequest.schedule(id, after: delay, from: holder) {
            WorkspaceFocusRequest.Conditions(
                canReachTarget: SessionStore.shared.ownerScene(of: id) == sceneID
                    && reachableServers.contains { $0.id == id },
                isBlocked: modalActive || AppLockCoordinator.shared.isLocked,
                focused: focusedPaneID()
            )
        } perform: { outcome in
            pendingFocusPaneID = nil
            switch outcome {
            case .focusTarget:
                existingViewModel(for: id)?.terminalController.becomeFirstResponder()
            case .lowerKeyboard:
                holder.flatMap { existingViewModel(for: $0) }?.terminalController.resignFirstResponder()
            case .nothing:
                break
            }
        }
    }

    /// The user chose, touched or left something, so no earlier request may move the keyboard any more.
    private func cancelFocusRequests() {
        pendingFocusPaneID = nil
        focusRequest.cancel()
    }

    private struct WorkspaceSlot: Identifiable {
        /// The member's id, not its place, so a pane keeps its view when another one closes.
        let id: UUID
        let index: Int
        let server: ServerProfile?
        let missingID: UUID?
    }

    private func workspaceSlots() -> [WorkspaceSlot] {
        // Extra members beyond the pane limit stay saved; the subtitle and route keep them.
        var slots: [WorkspaceSlot] = []
        for (i, id) in shownPaneIDs.enumerated() {
            if let server = resolveServer(id) {
                slots.append(WorkspaceSlot(id: id, index: i, server: server, missingID: nil))
            } else {
                slots.append(WorkspaceSlot(id: id, index: i, server: nil, missingID: id))
            }
        }
        return slots
    }

    /// In a named workplace the new pane belongs to this window only, until the user adds it to the workplace.
    private func add(_ server: ServerProfile) {
        closedPaneIDs.removeAll { $0 == server.id }
        if let savedWorkplace, !savedWorkplace.serverIDs.contains(server.id) {
            temporaryPaneIDs.append(server.id)
        }
        paneIDs.append(server.id)
    }

    /// Makes a temporary pane a member of the saved workplace.
    private func addToWorkplace(_ server: ServerProfile) {
        guard let workplace = savedWorkplace else {
            selectionError = "The workspace could not be updated. Try again."
            return
        }
        let previous = workplace.serverIDs
        if !previous.contains(server.id) {
            workplace.serverIDs = previous + [server.id]
        }
        do {
            try modelContext.save()
        } catch {
            workplace.serverIDs = previous
            Log.general.error("Failed to update workplace: \(error.localizedDescription, privacy: .private)")
            selectionError = "The workspace could not be updated. Try again."
            return
        }
        temporaryPaneIDs.removeAll { $0 == server.id }
        saveCurrentRoute(for: paneIDs)
    }

    private func remove(_ server: ServerProfile) {
        lastFocusedPaneID = focusedPaneID() ?? lastFocusedPaneID
        ShortcutSnippetDelivery.abandon(for: server)
        SessionStore.shared.remove(serverID: server.id)
        temporaryPaneIDs.removeAll { $0 == server.id }
        if let savedWorkplace, savedWorkplace.serverIDs.contains(server.id), !closedPaneIDs.contains(server.id) {
            closedPaneIDs.append(server.id)
        }
        let remaining = WorkplaceMembers.removing(server.id, from: paneIDs)
        paneIDs = remaining
        if remaining.isEmpty, !isWorkplaceBacked {
            // Otherwise the next launch opens the server just disconnected and connects again.
            RootRoutePersistence.clear(scene: sceneID)
        }
    }

    /// Removes an unavailable member from the layout and from the saved workplace.
    private func removeMissing(_ id: UUID) {
        do {
            try MissingMemberRemoval.remove(
                id,
                workplaceID: isWorkplaceBacked ? workplaceID : nil,
                paneIDs: &paneIDs,
                temporaryPaneIDs: &temporaryPaneIDs,
                context: modelContext
            )
        } catch {
            Log.general.error("Failed to update workplace: \(error.localizedDescription, privacy: .private)")
            selectionError = "The workspace could not be updated. Try again."
        }
    }

    /// Re-focuses the saved pane once its terminal exists. Focus is best effort.
    private func applyPendingFocus() {
        guard let id = pendingFocusPaneID else { return }
        requestKeyboard(for: id, after: .milliseconds(500), from: nil)
    }

    /// The window is active and App Lock does not cover it.
    private var terminalsAreInUse: Bool {
        scenePhase == .active && !AppLockCoordinator.shared.isLocked
    }

    /// Commands for the pane that has keyboard focus. With no single focused pane, or a sheet or prompt up,
    /// nothing is offered rather than guessing a target. Search, forwards and diagnostics belong to the
    /// full-screen terminal.
    private var commandActions: TerminalCommandActions {
        TerminalCommandActions.offered(
            closeTitle: "Disconnect and Close Pane",
            isBlocked: modalActive,
            isLocked: AppLockCoordinator.shared.isLocked,
            handlers: commandHandlers
        )
    }

    /// Any sheet or alert this window has up, those of its panes included.
    private var modalActive: Bool {
        showingPicker || showingAddServer || showingSnippets || snippetToConfirm != nil || selectionError != nil
            || disconnectQuestion != nil
            || reachableServers.contains { existingViewModel(for: $0.id)?.hasOpenPrompt == true }
    }

    private func commandHandlers() -> [TerminalCommand: () -> Void] {
        guard let id = focusedPaneID(),
              let server = activeServers.first(where: { $0.id == id }),
              let model = existingViewModel(for: id) else { return [:] }
        return WorkspacePaneCommands.handlers(
            for: model,
            in: .shared,
            using: modelContext,
            ask: { disconnectQuestion = $0 },
            close: { remove(server) }
        )
    }

    /// The pane whose terminal has keyboard focus in this window, if exactly one does.
    private func focusedPaneID() -> UUID? {
        let focused = reachableServers.filter {
            existingViewModel(for: $0.id)?.terminalController.isKeyboardFocused == true
        }
        return focused.count == 1 ? focused[0].id : nil
    }

    /// Pane labels; a repeated name gets its pane number so recipients stay distinguishable.
    private func paneLabel(for server: ServerProfile, at index: Int) -> String {
        let duplicated = visibleServers.filter { $0.displayName == server.displayName }.count > 1
        return duplicated ? "\(server.displayName) (pane \(index + 1))" : server.displayName
    }

    /// Runs once the snippet list has gone: fixes the recipient list, then asks for confirmation.
    private func beginPendingSnippet() {
        guard let snippet = pendingSnippet else { return }
        pendingSnippet = nil
        TermexTelemetry.feature(.snippets)
        // Only panes this window shows: a snippet must not run in a session the user cannot see here.
        let shown = visibleServers
        let reachable = Set(reachableServers.map(\.id))
        let connected = shown.enumerated().compactMap { index, server -> SnippetRecipient? in
            guard reachable.contains(server.id) else { return nil }
            guard existingViewModel(for: server.id)?.isConnected == true else { return nil }
            return snippetRecipient(for: server, label: paneLabel(for: server, at: index))
        }
        guard !connected.isEmpty else {
            selectionError = "No sessions are connected, so nothing can receive the snippet. Reconnect a pane and try again."
            return
        }
        if WorkspaceFocusTarget.snippetWouldChangeTarget(
            focused: snippetFocusedPaneID,
            recipients: connected.map(\.id)
        ) {
            let index = shown.firstIndex { $0.id == snippetFocusedPaneID }
            let label = index.map { paneLabel(for: shown[$0], at: $0) } ?? "The pane you were using"
            selectionError = "\(label) is not connected, so the snippet was not sent. Reconnect it, or tap another pane and try again."
            return
        }
        snippetRecipients = connected
        snippetToConfirm = snippet
    }

    private func snippetRecipient(for server: ServerProfile, label: String) -> SnippetRecipient {
        SnippetRecipient(id: server.id, label: label, session: snippetSession(of: server.id, in: .shared))
    }

    /// Runs a snippet that Shortcuts or Siri sent to one of the panes. It goes to that pane only.
    private func runShortcutSnippet(_ snippet: Snippet, on server: ServerProfile) {
        TermexTelemetry.feature(.snippets)
        // The user should see where the text goes.
        if switcherIsNeeded { bringToFront(server.id) }
        let recipient = snippetRecipient(for: server, label: server.displayName)
        let asksFirst = existingViewModel(for: server.id).map { snippetAsksFirst(snippet, in: $0) } ?? true
        guard asksFirst else {
            deliverSnippet(
                command: SnippetPlaceholders.substitute(snippet.command, values: [:]),
                insertMode: snippet.insertMode,
                sendMode: snippet.sendMode,
                scope: .pane(server.id),
                recipients: [recipient]
            )
            return
        }
        snippetFocusedPaneID = server.id
        snippetRecipients = [recipient]
        snippetToConfirm = snippet
    }

    /// Sends to the chosen panes. Those that dropped, moved, closed or got another session since the choice was
    /// offered are skipped and counted.
    private func deliverSnippet(
        command: String,
        insertMode: SnippetInsertMode,
        sendMode: SnippetSendMode,
        scope: SnippetDeliveryScope,
        recipients: [SnippetRecipient]
    ) {
        let payload = snippetPayload(command: command, insertMode: insertMode, sendMode: sendMode)
        let targets = workspaceSnippetTargets(
            for: scope,
            in: recipients,
            shown: visibleServers.map(\.id),
            scene: sceneID,
            store: .shared
        )
        let report = deliverSnippetPayload(payload, to: targets)
        if scope == .allConnected || !report.isComplete {
            selectionError = report.summary
        }
    }

    private func saveCurrentRoute(for serverIDs: [UUID]) {
        if isWorkplaceBacked, let workplaceID {
            let focus = focusedPaneID() ?? lastFocusedPaneID
            lastFocusedPaneID = WorkplaceMembers.retainedFocus(focus, members: serverIDs)
            RootRoutePersistence.save(
                .workplace(
                    workplaceID,
                    serverIDs: serverIDs,
                    focusedPaneID: lastFocusedPaneID,
                    temporaryServerIDs: temporaryPaneIDs,
                    closedServerIDs: closedPaneIDs
                ),
                scene: sceneID
            )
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

private struct UnavailablePaneView: View {
    let canRemoveFromWorkplace: Bool
    let onRemove: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Server unavailable", systemImage: "exclamationmark.triangle")
        } description: {
            Text("This server is not in your library, or has not loaded yet. The rest of the workspace is kept.")
        } actions: {
            if canRemoveFromWorkplace {
                Button("Remove from Workspace", role: .destructive, action: onRemove)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("workspace.removeUnavailable")
            }
        }
        .background(.background.secondary)
        .clipShape(.rect(cornerRadius: TermexDesign.Radius.card, style: .continuous))
    }
}

private struct WorkspaceServerPicker: View {
    @Environment(\.dismiss) private var dismiss
    let servers: [ServerProfile]
    let activeIDs: Set<UUID>
    /// In a named workplace the choice does not change the saved workplace.
    let addsTemporarily: Bool
    let onSelect: (ServerProfile) -> Void

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(servers) { server in
                        Button {
                            onSelect(server)
                            dismiss()
                        } label: {
                            TermexRowLabel(server.displayName, subtitle: "\(server.username)@\(server.hostname):\(server.port)")
                        }
                        .disabled(activeIDs.contains(server.id))
                        .accessibilityIdentifier("workspace.server.\(server.displayName)")
                    }
                } footer: {
                    if addsTemporarily {
                        Text("Adds the session to this window only. To keep it, choose Add to Workspace in the options of its pane.")
                    }
                }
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

@MainActor
func snippetSession(of serverID: UUID, in store: SessionStore) -> SnippetSession? {
    store.existingViewModel(for: serverID).map {
        SnippetSession(endCount: store.sessionEndCount(for: serverID), shellGeneration: $0.shellGeneration)
    }
}

/// Resolves the chosen recipients again right before a snippet is sent. While the sheet is open, the window can
/// lose a pane to another window, or a session can end and a new one start for the same server. Such a
/// recipient is skipped, and its text goes nowhere else.
@MainActor
func workspaceSnippetTargets(
    for scope: SnippetDeliveryScope,
    in recipients: [SnippetRecipient],
    shown: [UUID],
    scene: String,
    store: SessionStore
) -> [SnippetDeliveryTarget] {
    let chosen = snippetRecipientIDs(for: scope, in: recipients)
    let reachable = WorkspaceFocusTarget.reachable(shown, scene: scene) { store.ownerScene(of: $0) }
    return recipients.filter { chosen.contains($0.id) }.map { recipient in
        let target: any SnippetDispatchTarget
        if reachable.contains(recipient.id),
           snippetSession(of: recipient.id, in: store) == recipient.session,
           let viewModel = store.existingViewModel(for: recipient.id) {
            target = SessionSnippetTarget(viewModel)
        } else {
            target = ClosedSnippetTarget()
        }
        return SnippetDeliveryTarget(id: recipient.id, label: recipient.label, target: target)
    }
}

/// What the Terminal menu and hardware shortcuts do in the focused pane.
@MainActor
enum WorkspacePaneCommands {
    /// `ask` gets the question to show before `close` may run, or nil when the pane has closed at once.
    static func handlers(
        for model: TerminalSessionViewModel,
        in store: SessionStore,
        using modelContext: ModelContext,
        ask: @escaping (DisconnectQuestion?) -> Void,
        close: @escaping () -> Void
    ) -> [TerminalCommand: () -> Void] {
        let controller = model.terminalController
        let serverID = model.server.id
        var handlers: [TerminalCommand: () -> Void] = [
            .closeTerminal: { ask(store.requestDisconnect(of: serverID, disconnect: close)) },
            .clearScreen: { controller.clearScreen() },
            .clearScrollback: { controller.clearScrollback() },
            .resetTerminal: { controller.resetTerminal() }
        ]
        if !model.isConnected {
            handlers[.reconnect] = { model.recoveryActions(using: modelContext).reconnect() }
        }
        return handlers
    }
}

/// Stands in for a pane whose session can no longer be reached from this window.
private final class ClosedSnippetTarget: SnippetDispatchTarget {
    var isConnected: Bool { false }
    func sendSnippetPayload(_ payload: String) {}
}
