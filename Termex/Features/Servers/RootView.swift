import os
import SSHCore
import SwiftData
import SwiftUI

struct RootView: View {
    private enum Route: Hashable {
        case server(UUID)
        case workplace(UUID)
        case workspace([UUID])
        case multiTerminal
        case settings
        case sshConfig
        case sharedServers
        case keys
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModeManager.self) private var appModeManager

    @Query(sort: ShortcutRecords.serverOrder) private var servers: [ServerProfile]
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @Query(sort: \Workplace.name) private var workplaces: [Workplace]
    private var sessionStore: SessionStore = .shared
    /// Identifies this window. Persisted per scene so a restored window finds its own route.
    @SceneStorage("termex.sceneID") private var storedSceneID = ""
    @State private var fallbackSceneID = UUID().uuidString
    private var sceneID: String { storedSceneID.isEmpty ? fallbackSceneID : storedSceneID }
    @Bindable private var appLock = AppLockCoordinator.shared
    @State private var showingAddServer = false
    @State private var showingAddWorkplace = false
    @State private var serverIDToEdit: UUID?
    @State private var workplaceToEdit: Workplace?
    @State private var path = NavigationPath()
    @State private var didAutoOpenOnboardingServer = false
    @State private var didRestoreLastRoute = false
    @State private var pendingAutoOpenServerID: UUID?
    @State private var pendingAutoOpenTask: Task<Void, Never>?
    @State private var pendingShortcut: ShortcutRequestEnvelope?
    @State private var shortcutExpiryTask: Task<Void, Never>?
    @State private var routeServerCache: [UUID: ServerProfile] = [:]
    @State private var showingDemoTerminal = false
    @State private var showingTransfersSheet = false
    /// Unfinished and failed transfers of servers that were not opened since the launch.
    @State private var detachedTransferCount = 0
    @State private var showingQuickConnect = false
    @State private var showingTailnetImport = false
    @State private var quickConnectInput = ""
    @State private var quickConnectError: String?
    @State private var quickConnectDraft: QuickConnectDraft?
    @State private var serverDeletionError: String?
    @State private var rowActionError: String?
    @State private var serverPendingDeletion: ServerProfile?
    @State private var serverIDPendingDisconnect: UUID?
    @State private var workplacePendingDeletion: Workplace?
    @State private var serverSearch = ""
    @State private var credentialHealth = CredentialHealthStore()
    /// Profiles of one-off sessions, shared by every window because a session outlives the
    /// window that opened it.
    private static var oneOffServers = OneOffServers()
    @AppStorage("termex.serverSort") private var serverSortRaw = ServerListSortKey.name.rawValue
    private let transferRegistry = TransferEngineRegistry.shared
    private let incomingURLRouter = IncomingURLRouter.shared
    private let onAutoOpenConsumed: (() -> Void)?

    init(
        autoOpenServerID: UUID? = nil,
        onAutoOpenConsumed: (() -> Void)? = nil
    ) {
        _pendingAutoOpenServerID = State(initialValue: autoOpenServerID)
        self.onAutoOpenConsumed = onAutoOpenConsumed
    }

    var body: some View {
        ZStack {
            NavigationStack(path: $path) {
                List {
                    if appModeManager.isDemoMode {
                        Section {
                            HStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(TermexDesign.Brand.accent)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Demo Mode")
                                        .font(TermexDesign.Typography.rowTitle)
                                    Text("Open Demo Server to try the terminal, Files, transfers and forwards. Live SSH is off.")
                                        .font(TermexDesign.Typography.helper)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    switch dashboardContent {
                    case .empty:
                        activeSessionsSection
                        needsAttentionSection
                        emptyStateSection
                    case .search:
                        searchResultSections
                    case .library:
                        librarySections
                    }

                    if dashboardContent != .search {
                        toolsSection
                    }

                    if UITestBootstrap.isEnabled, !UITestBootstrap.isCapturingScreenshots, dashboardContent != .search {
                        Section("UI Testing") {
                            Button("Open Demo Terminal") {
                                showingDemoTerminal = true
                            }
                            .accessibilityIdentifier("root.openDemoTerminal")
                        }
                    }

                    if dashboardContent != .search {
                        Section {
                            NavigationLink(value: Route.settings) {
                                Label("Settings", systemImage: "gearshape")
                            }
                            .accessibilityIdentifier("root.settings")
                        }
                    }
                }
                .navigationTitle("Termex")
                .screenTitleStyle()
                .listStyle(.insetGrouped)
                .searchable(text: $serverSearch, prompt: "Search servers and workspaces")
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .toolbar {
                    if servers.count > 4 {
                        ToolbarItem(placement: .topBarLeading) {
                            Menu {
                                Picker("Sort", selection: $serverSortRaw) {
                                    ForEach(ServerListSortKey.allCases, id: \.rawValue) { sort in
                                        Label(sort.label, systemImage: sort.systemImage).tag(sort.rawValue)
                                    }
                                }
                            } label: {
                                Image(systemName: "arrow.up.arrow.down")
                            }
                            .accessibilityLabel("Sort servers")
                            .accessibilityIdentifier("root.sortServers")
                        }
                    }
                    if runningTransferCount > 0 {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                showingTransfersSheet = true
                            } label: {
                                TransferToolbarBadge(registry: transferRegistry)
                            }
                            .accessibilityLabel("Transfers")
                            .accessibilityIdentifier("transfers.toolbarBadge")
                        }
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            Button {
                                requestAddServer()
                            } label: {
                                Label("Add Server", systemImage: "server.rack")
                            }
                            .accessibilityIdentifier("root.addServer")
                            Button {
                                showingAddWorkplace = true
                            } label: {
                                Label("Add Workspace", systemImage: "folder")
                            }
                            Divider()
                            otherWaysToAddItems(idPrefix: "root")
                        } label: {
                            Image(systemName: "plus")
                        }
                        .accessibilityIdentifier("root.addMenu")
                    }
                }
                .navigationDestination(for: Route.self) { route in
                    switch route {
                    case let .server(serverID):
                        ServerRouteView(
                            serverID: serverID,
                            initialServer: routeServerCache[serverID]
                        ) {
                            closeNavigationPath()
                        }
                    case let .workplace(workplaceID):
                        if let workplace = resolvedWorkplace(for: workplaceID) {
                            let saved = RootRoutePersistence.load(scene: sceneID)
                            let savedForThis = saved.kind == .workplace && saved.id == workplace.id
                            let members = WorkplaceMembers.merged(
                                savedRouteIDs: savedForThis ? saved.serverIDs : [],
                                workplaceIDs: workplace.serverIDs,
                                temporaryIDs: savedForThis ? saved.temporaryServerIDs : [],
                                closedIDs: savedForThis ? saved.closedServerIDs : []
                            )
                            TerminalWorkspaceView(
                                workplaceBacked: true,
                                workplaceID: workplace.id,
                                initialMemberIDs: members,
                                initialFocusedPaneID: savedForThis
                                    ? WorkplaceMembers.retainedFocus(saved.focusedPaneID, members: members)
                                    : nil,
                                initialTemporaryIDs: savedForThis ? saved.temporaryServerIDs : [],
                                initialClosedIDs: savedForThis ? saved.closedServerIDs : []
                            )
                        } else {
                            ContentUnavailableView(
                                "Workspace Not Found",
                                systemImage: "exclamationmark.triangle",
                                description: Text("The workspace could not be loaded.")
                            )
                        }
                    case let .workspace(ids):
                        let workspaceServers = orderedServers(from: ids)
                        if workspaceServers.isEmpty {
                            ContentUnavailableView(
                                "Workspace Empty",
                                systemImage: "rectangle.split.2x2",
                                description: Text("The saved workspace no longer contains valid servers.")
                            )
                        } else {
                            TerminalWorkspaceView(initialServers: workspaceServers)
                        }
                    case .multiTerminal:
                        TerminalWorkspaceView()
                    case .settings:
                        SettingsView()
                    case .sshConfig:
                        SSHConfigHostsView()
                    case .sharedServers:
                        SharedServersView()
                    case .keys:
                        KeysView()
                    }
                }
            }
            .allowsHitTesting(!sensitiveContentIsBlocked)
            .accessibilityHidden(sensitiveContentIsBlocked)
            .overlay(alignment: .top) {
                if !sensitiveContentIsBlocked {
                    ShortcutFeedbackBanner()
                }
            }
            .sheet(isPresented: $showingAddServer) {
                EditServerView(server: nil)
            }
            .sheet(isPresented: $showingAddWorkplace) {
                EditWorkplaceView(workplace: nil)
            }
            .sheet(
                isPresented: Binding(
                    get: { serverIDToEdit != nil },
                    set: { isPresented in
                        if !isPresented {
                            serverIDToEdit = nil
                        }
                    }
                )
            ) {
                if let serverID = serverIDToEdit,
                   let server = resolvedServer(for: serverID)
                {
                    EditServerView(server: server)
                } else {
                    ContentUnavailableView(
                        "Server Not Found",
                        systemImage: "exclamationmark.triangle",
                        description: Text("The server could not be loaded.")
                    )
                }
            }
            .sheet(item: $workplaceToEdit) { workplace in
                EditWorkplaceView(workplace: workplace)
            }
            .fullScreenCover(isPresented: $showingDemoTerminal) {
                NavigationStack {
                    DemoTerminalView()
                }
            }
            .fullScreenCover(isPresented: $showingTransfersSheet) {
                TransfersSheet(registry: transferRegistry, onOpenServer: { openServer($0) })
            }
            .onChange(of: transferRegistry.engineList.count, initial: true) { countDetachedTransfers() }
            .onChange(of: showingTransfersSheet) { countDetachedTransfers() }
            .onChange(of: transferRegistry.detachedRemovalRevision) { countDetachedTransfers() }
            .sheet(isPresented: $showingTailnetImport) {
                TailnetImportView()
            }
            .alert("Could Not Delete Server", isPresented: Binding(
                get: { serverDeletionError != nil },
                set: { if !$0 { serverDeletionError = nil } }
            )) {
                Button("OK", role: .cancel) { serverDeletionError = nil }
            } message: {
                Text(serverDeletionError ?? "Please try again.")
            }
            .alert("Could Not Update", isPresented: Binding(
                get: { rowActionError != nil },
                set: { if !$0 { rowActionError = nil } }
            )) {
                Button("OK", role: .cancel) { rowActionError = nil }
            } message: {
                Text(rowActionError ?? "Please try again.")
            }
            .confirmationDialog(
                "Delete \(serverPendingDeletion?.displayName ?? "server")?",
                isPresented: Binding(
                    get: { serverPendingDeletion != nil },
                    set: { if !$0 { serverPendingDeletion = nil } }
                ),
                titleVisibility: .visible,
                presenting: serverPendingDeletion
            ) { server in
                Button("Delete Server", role: .destructive) {
                    serverPendingDeletion = nil
                    deleteServer(server)
                }
                Button("Cancel", role: .cancel) { serverPendingDeletion = nil }
            } message: { server in
                Text(deletionMessage(for: server))
            }
            .confirmationDialog(
                "Delete \(workplacePendingDeletion?.name ?? "workspace")?",
                isPresented: Binding(
                    get: { workplacePendingDeletion != nil },
                    set: { if !$0 { workplacePendingDeletion = nil } }
                ),
                titleVisibility: .visible,
                presenting: workplacePendingDeletion
            ) { workplace in
                Button("Delete Workspace", role: .destructive) {
                    workplacePendingDeletion = nil
                    deleteWorkplace(workplace)
                }
                Button("Cancel", role: .cancel) { workplacePendingDeletion = nil }
            } message: { _ in
                Text("The workspace is removed. Its servers are kept.")
            }
            .disconnectConfirmation(for: $serverIDPendingDisconnect) { SessionStore.shared.remove(serverID: $0) }
            .alert("Quick Connect", isPresented: $showingQuickConnect) {
                TextField("user@host:port", text: $quickConnectInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Connect") {
                    handleQuickConnect()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(quickConnectError ?? "Enter user@host or user@host:port. You can review it before anything is saved.")
            }
            .sheet(item: $quickConnectDraft) { draft in
                QuickConnectConfirmationView(
                    draft: draft,
                    servers: servers,
                    onOpenSaved: { server in
                        quickConnectDraft = nil
                        openServer(server)
                    },
                    onConnect: { target in
                        quickConnectDraft = nil
                        connectOnce(to: target)
                    },
                    onSaveAndConnect: { target in
                        saveAndConnect(to: target)
                    },
                    onCancel: { quickConnectDraft = nil }
                )
            }
        }
        .modifier(RemovedMoshNoticeAlert(
            serverCount: RemovedMoshNotice.serverCount(storedTransports: servers.map(\.connectionTransportRaw)),
            isOnMainScreen: path.isEmpty,
            forwardsAgent: {
                RemovedMoshNotice.forwardsAgent(
                    servers.filter { $0.connectionTransportRaw == ConnectionTransport.removedMoshRawValue }
                        .map { ServerSnapshot(server: $0) }
                )
            }
        ))
        .environment(\.termexSceneID, sceneID)
        .background {
            SceneSessionReader { identifier in
                sessionStore.registerScene(id: sceneID, sessionIdentifier: identifier)
            }
        }
        .background { LiveActivityUpdater(activeSessions: activeSessionCount) }
        .background { ShortcutParameterUpdater() }
        .animation(TermexDesign.Motion.standard, value: appLock.isLocked)
        .animation(TermexDesign.Motion.standard, value: scenePhase)
        .onAppear {
            let isNewScene = storedSceneID.isEmpty
            if isNewScene {
                storedSceneID = fallbackSceneID
                if !sessionStore.hasOtherScene(than: sceneID) {
                    RootRoutePersistence.adoptLastWindow(scene: sceneID)
                }
            }
            _ = sessionStore.isLaunchWindow(sceneID)
            if scenePhase == .active { sessionStore.noteSceneActive(sceneID) }
            try? AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(modelContext.container))
            consumeIncomingURLIfNeeded()
            if !sensitiveContentIsBlocked {
                consumeShortcutRequestIfNeeded()
            }
            // An extra window opens at the library; it must not reopen what another window shows.
            if isNewScene, sessionStore.hasOtherScene(than: sceneID) {
                didRestoreLastRoute = true
            }
            guard !didAutoOpenOnboardingServer, !didRestoreLastRoute else { return }

            if let serverID = pendingAutoOpenServerID {
                didAutoOpenOnboardingServer = true
                didRestoreLastRoute = true
                Log.sessionDebug("root auto-open onboarding server id=\(serverID.uuidString)")
                schedulePendingAutoOpen()
                return
            }

            restoreLastRouteIfNeeded()
        }
        .onChange(of: sensitiveContentIsBlocked) { _, blocked in
            if !blocked {
                consumeShortcutRequestIfNeeded()
                schedulePendingAutoOpen()
                restoreLastRouteIfNeeded()
            }
        }
        .onAppear { refreshCredentialHealth() }
        .onChange(of: CredentialHealthInputs(servers: servers, keys: keys)) { _, _ in
            refreshCredentialHealth()
        }
        .onReceive(NotificationCenter.default.publisher(for: LocalSecureStore.didChangeNotification)) { _ in
            credentialHealth.invalidate()
            refreshCredentialHealth()
        }
        .onChange(of: servers.map(\.id)) { _, _ in
            restoreLastRouteIfNeeded()
            schedulePendingAutoOpen()
        }
        .onChange(of: path.isEmpty) { _, isEmpty in
            // Only an open route needs the cache; kept longer, it would hold one-off profiles
            // after their session has ended.
            guard isEmpty else { return }
            routeServerCache.removeAll()
            // Every way back to the library ends here, the system's Back button included. Otherwise the next
            // launch opens the screen that the user has left.
            RootRoutePersistence.clear(scene: sceneID)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                sessionStore.rememberWindow(sceneID)
                sessionStore.sceneDidEnterBackground(sceneID)
                TransferEngineRegistry.shared.livenessGuard.handleAppDidEnterBackground()
            case .active:
                if !AppModeManager.isDemoModeEnabled() { TermexTelemetry.recordSetup(authModes: servers.map(\.authModeRaw)) }
                try? AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(modelContext.container))
                TransferEngineRegistry.shared.livenessGuard.handleAppWillEnterForeground()
                if !appLock.isLocked {
                    sessionStore.sceneDidBecomeActive(sceneID, using: modelContext)
                    resumeTransfersPausedInBackground()
                    consumeIncomingURLIfNeeded()
                    consumeShortcutRequestIfNeeded()
                }
            case .inactive:
                sessionStore.rememberWindow(sceneID)
            @unknown default:
                break
            }
        }
        .onChange(of: appLock.isLocked) { wasLocked, isLocked in
            guard wasLocked, !isLocked, scenePhase == .active else { return }
            try? AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(modelContext.container))
            sessionStore.sceneDidBecomeActive(sceneID, using: modelContext)
            resumeTransfersPausedInBackground()
            consumeIncomingURLIfNeeded()
            consumeShortcutRequestIfNeeded()
            schedulePendingAutoOpen()
        }
        .onChange(of: NetworkMonitor.shared.isConnected) { previousConnection, isConnected in
            guard isConnected, !previousConnection, scenePhase == .active, !appLock.isLocked else { return }
            sessionStore.networkDidRestore(using: modelContext)
            transferRegistry.retryAllResumableIfNetworkAvailable()
        }
        .onChange(of: NetworkMonitor.shared.connectedPathChangeID) { _, _ in
            guard scenePhase == .active, !appLock.isLocked else { return }
            sessionStore.networkPathDidChange()
        }
        .onOpenURL { url in
            // Tells the router which window received the link.
            incomingURLRouter.handle(url, sceneID: sceneID)
        }
        .onChange(of: incomingURLRouter.pendingSSHInput) { _, value in
            guard value != nil else { return }
            consumeIncomingURLIfNeeded()
        }
    }

    // MARK: - Dashboard sections

    private var emptyStateSection: some View {
        Section {
            VStack(spacing: 14) {
                Image(systemName: "terminal")
                    .font(.largeTitle)
                    .foregroundStyle(TermexDesign.Brand.accent)
                    .accessibilityHidden(true)
                Text("Welcome to Termex")
                    .font(.title3.weight(.semibold))
                Text("Add a server to start your first session. Your tmux sessions keep running if the app disconnects.")
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button {
                    requestAddServer()
                } label: {
                    Label("Add Server", systemImage: "server.rack")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .accessibilityIdentifier("root.empty.addServer")
                Menu {
                    otherWaysToAddItems(idPrefix: "root.empty")
                } label: {
                    Text("Other Ways to Add")
                        .font(TermexDesign.Typography.helper)
                }
                .accessibilityIdentifier("root.empty.otherWays")
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder
    private func otherWaysToAddItems(idPrefix: String) -> some View {
        Button {
            showingQuickConnect = true
        } label: {
            Label("Quick Connect", systemImage: "bolt.fill")
        }
        .accessibilityIdentifier("\(idPrefix).quickConnect")
        Button {
            path.append(Route.sshConfig)
        } label: {
            Label("Import SSH Config", systemImage: "doc.text.magnifyingglass")
        }
        .accessibilityIdentifier("\(idPrefix).sshConfig")
        Button {
            path.append(Route.sharedServers)
        } label: {
            Label("Shared Servers", systemImage: "person.2")
        }
        .accessibilityIdentifier("\(idPrefix).sharedServers")
        Button {
            showingTailnetImport = true
        } label: {
            Label("Import Tailnet", systemImage: "point.3.connected.trianglepath.dotted")
        }
        .accessibilityIdentifier("\(idPrefix).importTailnet")
    }

    @ViewBuilder
    private var searchResultSections: some View {
        let matchingServers = filteredServers
        let matchingWorkplaces = DashboardLayout.workplaces(
            workplaces,
            matching: serverSearch,
            matchingServers: matchingServers
        )
        if matchingServers.isEmpty && matchingWorkplaces.isEmpty {
            Section {
                ContentUnavailableView.search(text: serverSearch)
            }
        } else {
            if !matchingWorkplaces.isEmpty {
                Section("Workspaces") {
                    ForEach(matchingWorkplaces) { workplace in
                        workplaceRow(workplace)
                    }
                }
            }
            if !matchingServers.isEmpty {
                let colliding = ServerRowFormatter.collidingNames(servers)
                Section("Servers") {
                    ForEach(matchingServers) { server in
                        serverRow(server, colliding: colliding, idPrefix: "root.server")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var librarySections: some View {
        let colliding = ServerRowFormatter.collidingNames(servers)
        let ordered = filteredServers
        let pinned = ordered.filter(\.isFavorite)
        let others = ordered.filter { !$0.isFavorite }

        activeSessionsSection
        resumableSessionsSection(colliding: colliding)

        needsAttentionSection

        if !pinned.isEmpty {
            Section("Pinned") {
                ForEach(pinned) { server in
                    serverRow(server, colliding: colliding, idPrefix: "root.server")
                }
            }
        }

        if !workplaces.isEmpty {
            Section("Workspaces") {
                ForEach(workplaces) { workplace in
                    workplaceRow(workplace)
                }
            }
        }

        if !others.isEmpty {
            Section(pinned.isEmpty ? "Servers" : "All Servers") {
                ForEach(others) { server in
                    serverRow(server, colliding: colliding, idPrefix: "root.server")
                }
            }
        }
    }

    @ViewBuilder
    private var activeSessionsSection: some View {
        let active = activeSessionServers
        let oneOff = oneOffSessionServers
        if !active.isEmpty || !oneOff.isEmpty {
            let colliding = ServerRowFormatter.collidingNames(servers + oneOff)
            Section("Active Sessions") {
                ForEach(active) { server in
                    serverRow(server, colliding: colliding, idPrefix: "root.active")
                }
                ForEach(oneOff) { server in
                    oneOffSessionRow(server, colliding: colliding)
                }
            }
        }
    }

    /// tmux sessions from an earlier launch that no window has opened again.
    @ViewBuilder
    private func resumableSessionsSection(colliding: Set<String>) -> some View {
        let resumable = servers.filter { $0.usePersistentTmux && sessionStore.isWaitingToResume($0.id) }
        if !resumable.isEmpty {
            Section("Sessions to Resume") {
                ForEach(resumable) { server in
                    serverRow(server, colliding: colliding, idPrefix: "root.resume")
                }
            }
        }
    }

    @ViewBuilder
    private var needsAttentionSection: some View {
        let summaries = DashboardLayout.summaries(
            transfersNeedingAttention: transfersNeedingAttentionCount,
            credentialIssues: credentialIssueCount
        )
        if !summaries.isEmpty {
            Section("Needs Attention") {
                ForEach(summaries, id: \.self) { summary in
                    summaryRow(summary)
                }
            }
        }
    }

    @ViewBuilder
    private func summaryRow(_ summary: DashboardLayout.Summary) -> some View {
        switch summary {
        case let .transfersNeedingAttention(count):
            Button {
                showingTransfersSheet = true
            } label: {
                Label(
                    "\(TermexDesign.plural(count, "transfer")) \(count == 1 ? "needs" : "need") attention",
                    systemImage: "arrow.up.arrow.down"
                )
            }
            .accessibilityIdentifier("root.summary.transfers")
        case let .credentialIssues(count):
            NavigationLink(value: Route.keys) {
                Label(
                    TermexDesign.plural(count, "credential issue"),
                    systemImage: "exclamationmark.triangle.fill"
                )
                .foregroundStyle(.orange)
            }
            .accessibilityIdentifier("root.summary.issues")
        }
    }

    private var toolsSection: some View {
        Section("Tools") {
            #if DEBUG
                if UITestBootstrap.isEnabled {
                    Button("Demo Terminal") {
                        showingDemoTerminal = true
                    }
                    .accessibilityIdentifier("root.demoTerminal")
                }
            #endif
            // By value, so that `path` knows when the workspace is left.
            NavigationLink(value: Route.multiTerminal) {
                Label("Workspace", systemImage: "rectangle.split.2x2")
            }
            NavigationLink {
                SnippetsView()
            } label: {
                Label("Snippets", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            NavigationLink {
                KeysView()
            } label: {
                Label("Keys", systemImage: "key")
            }
            NavigationLink {
                CertificatesView()
            } label: {
                Label("Certificates", systemImage: "doc.text")
            }
            NavigationLink {
                KnownHostsView()
            } label: {
                Label("Known Hosts", systemImage: "lock.shield")
            }
        }
    }

    private func workplaceRow(_ workplace: Workplace) -> some View {
        NavigationLink(value: Route.workplace(workplace.id)) {
            TermexRowLabel(
                workplace.name,
                subtitle: TermexDesign.plural(workplace.serverIDs.count, "server")
            )
        }
        .swipeActions(edge: .leading) {
            Button {
                workplaceToEdit = workplace
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                workplacePendingDeletion = workplace
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private func serverRow(_ server: ServerProfile, colliding: Set<String>, idPrefix: String) -> some View {
        Button {
            openServer(server)
        } label: {
            ServerRowLabel(
                name: server.displayName,
                subtitle: ServerRowFormatter.subtitle(for: server, collidingNames: colliding),
                state: rowState(for: server),
                warning: credentialHealth.summary(for: server),
                isPinned: server.isFavorite
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("\(idPrefix).\(server.displayName)")
        .contextMenu {
            Button {
                toggleFavorite(server)
            } label: {
                Label(server.isFavorite ? "Unpin" : "Pin",
                      systemImage: server.isFavorite ? "pin.slash" : "pin")
            }
            Button {
                serverIDToEdit = server.id
            } label: {
                Label("Edit Server", systemImage: "pencil")
            }
            Button {
                duplicateServer(server)
            } label: {
                Label("Duplicate Server", systemImage: "plus.square.on.square")
            }
            if SessionStore.shared.hasSession(for: server.id) {
                Button {
                    disconnect(server.id)
                } label: {
                    Label("Disconnect Server", systemImage: "xmark")
                }
            }
            Button(role: .destructive) {
                serverPendingDeletion = server
            } label: {
                Label("Delete Server", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                toggleFavorite(server)
            } label: {
                Label(server.isFavorite ? "Unpin" : "Pin",
                      systemImage: server.isFavorite ? "pin.slash" : "pin")
            }
            .tint(.yellow)
            Button {
                serverIDToEdit = server.id
            } label: {
                Label("Edit", systemImage: "pencil")
            }
            .tint(.blue)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                serverPendingDeletion = server
            } label: {
                Label("Delete", systemImage: "trash")
            }
            if SessionStore.shared.hasSession(for: server.id) {
                Button {
                    disconnect(server.id)
                } label: {
                    Label("Disconnect", systemImage: "xmark")
                }
                .tint(.orange)
            }
        }
    }

    /// A Quick Connect session that was not saved: there is no record to edit, pin or delete.
    private func oneOffSessionRow(_ server: ServerProfile, colliding: Set<String>) -> some View {
        Button {
            openOneOffSession(server)
        } label: {
            ServerRowLabel(
                name: server.displayName,
                subtitle: "\(ServerRowFormatter.subtitle(for: server, collidingNames: colliding)) · Not saved",
                state: rowState(for: server)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityIdentifier("root.oneOff.\(server.displayName)")
        .contextMenu {
            Button {
                openOneOffSession(server)
            } label: {
                Label("Open", systemImage: "terminal")
            }
            Button {
                disconnect(server.id)
            } label: {
                Label("Disconnect", systemImage: "xmark")
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                disconnect(server.id)
            } label: {
                Label("Disconnect", systemImage: "xmark")
            }
            .tint(.orange)
        }
    }

    private func disconnect(_ serverID: UUID) {
        if SessionStore.shared.disconnectStopsCommands(for: serverID) {
            serverIDPendingDisconnect = serverID
        } else {
            SessionStore.shared.remove(serverID: serverID)
        }
    }

    /// The profile is not in the library, so no route is saved for the next launch.
    private func openOneOffSession(_ server: ServerProfile) {
        routeServerCache[server.id] = server
        path.append(Route.server(server.id))
    }

    private func openServer(_ server: ServerProfile) {
        routeServerCache[server.id] = server
        RootRoutePersistence.save(.server(server.id), scene: sceneID)
        path.append(Route.server(server.id))
    }

    private var filteredServers: [ServerProfile] {
        let sort = ServerListSortKey(rawValue: serverSortRaw) ?? .name
        // Read once: every single look-up converts the whole saved list.
        let dates = sort == .recent ? LastConnectedStore.shared.allDates() : [:]
        return ServerListOrdering.ordered(
            servers,
            sort: sort,
            search: serverSearch,
            lastConnected: { dates[$0.id] }
        )
    }

    private func toggleFavorite(_ server: ServerProfile) {
        let previous = server.isFavorite
        server.isFavorite = !previous
        do {
            try modelContext.save()
        } catch {
            // Put the row back as it was so the list matches what is saved.
            server.isFavorite = previous
            Log.general.error("Failed to update favourite: \(error.localizedDescription, privacy: .private)")
            rowActionError = "\(server.displayName) could not be \(previous ? "unpinned" : "pinned"): \(error.localizedDescription)"
        }
    }

    /// Saves the copy first and then opens it in the form, so that leaving the form loses nothing.
    private func duplicateServer(_ server: ServerProfile) {
        do {
            serverIDToEdit = try ServerDuplicate.save(of: server, among: servers, context: modelContext).id
        } catch {
            Log.general.error("Failed to duplicate server: \(error.localizedDescription, privacy: .private)")
            rowActionError = "\(server.displayName) could not be duplicated: \(error.localizedDescription)"
        }
    }

    /// Connected sessions only; connecting ones are not yet live for the Live Activity.
    private var activeSessionCount: Int {
        (servers + oneOffSessionServers).filter { sessionStore.isConnected(serverID: $0.id) }.count
    }

    /// Servers with a live session, or one that is connecting or reconnecting.
    private var activeSessionServers: [ServerProfile] {
        servers.filter { rowState(for: $0) != .idle }
    }

    /// Quick Connect sessions that were not saved, in the order they were opened. One that has
    /// dropped stays listed, because no other screen leads back to it or can close it.
    private var oneOffSessionServers: [ServerProfile] {
        sessionStore.sessionServerIDs.compactMap { Self.oneOffServers[$0] }
    }

    private func rowState(for server: ServerProfile) -> ServerRowState {
        ServerRowState.resolve(
            isConnected: sessionStore.isConnected(serverID: server.id),
            phase: sessionStore.connectionPhase(serverID: server.id)
        )
    }

    private var transfersNeedingAttentionCount: Int {
        TransferClassification.needsAttention(
            transferRegistry.needsAttentionTransfers + TransferUITestFixtures.active
        ).count + detachedTransferCount
    }

    private func countDetachedTransfers() {
        let context = ModelContext(modelContext.container)
        if let saved = try? context.fetch(FetchDescriptor<TransferRecord>()) {
            detachedTransferCount = transferRegistry.transfersWithoutEngine(in: saved).count
        }
    }

    private var dashboardContent: DashboardLayout.Content {
        DashboardLayout.content(
            serverCount: servers.count,
            workplaceCount: workplaces.count,
            search: serverSearch
        )
    }

    private var runningTransferCount: Int {
        transferRegistry.inProgressTransfers.count
            + TransferClassification.inProgress(TransferUITestFixtures.active).count
    }

    private var credentialIssueCount: Int {
        credentialHealth.issueCount
    }

    private func refreshCredentialHealth() {
        credentialHealth.refresh(servers: servers, keys: keys)
    }


    private func requestAddServer() {
        showingAddServer = true
    }

    /// Validates the typed input and opens the editable confirmation. Nothing is
    /// opened or saved here; an invalid input keeps the draft in the alert.
    private func handleQuickConnect() {
        quickConnectError = nil
        switch QuickConnectParser.evaluate(quickConnectInput) {
        case let .success(request):
            quickConnectInput = ""
            quickConnectDraft = QuickConnectDraft(request: request)
        case let .failure(error):
            quickConnectInput = QuickConnectParser.removingPassword(from: quickConnectInput)
            quickConnectError = error.errorDescription
            showingQuickConnect = true
        }
    }

    /// One-off session: the profile is never inserted into the model context, so it
    /// is not in the library and is not offered for route restoration. Its row under
    /// Active Sessions leads back to it.
    private func connectOnce(to target: QuickConnectTarget) {
        let server = ServerProfile(
            name: target.hostname,
            hostname: target.hostname,
            port: target.port,
            username: target.username,
            authModeRaw: AuthMode.auto.rawValue
        )
        Self.oneOffServers.insert(server)
        openOneOffSession(server)
    }

    /// Inserts only after the explicit Save & Connect action. Returns an error message on failure.
    private func saveAndConnect(to target: QuickConnectTarget) -> String? {
        // Quick Connect creates a saved server, so the writer counts it against the limit.
        let server = ServerProfile(
            name: target.hostname,
            hostname: target.hostname,
            port: target.port,
            username: target.username,
            authModeRaw: AuthMode.auto.rawValue
        )
        do {
            try ServerProfileWriter.insertImported([server], context: modelContext)
        } catch {
            return "Could not save this server: \(error.localizedDescription)"
        }
        quickConnectDraft = nil
        openServer(server)
        return nil
    }

    private func consumeShortcutRequestIfNeeded() {
        guard !sensitiveContentIsBlocked else { return }
        let feedback = ShortcutFeedbackCenter.shared
        switch TermexShortcutRequestStore().consumePending() {
        case .none:
            return
        case .expired(let envelope):
            feedback.show(.failure, "A shortcut request expired before Termex could act on it. Nothing was sent.", requestID: envelope.id)
        case .request(let envelope):
            // A newer request supersedes any wait still in progress.
            pendingAutoOpenTask?.cancel()
            pendingAutoOpenTask = nil
            pendingShortcut = envelope
            pendingAutoOpenServerID = envelope.request.serverID
            didRestoreLastRoute = true
            feedback.show(.progress, "Waiting for the server to load…", requestID: envelope.id)
            watchShortcutExpiry(envelope)
            schedulePendingAutoOpen()
        }
    }

    /// Single owner of expiry feedback: if the request is still undelivered
    /// when it expires, drop it and say so.
    private func watchShortcutExpiry(_ envelope: ShortcutRequestEnvelope) {
        shortcutExpiryTask?.cancel()
        shortcutExpiryTask = Task { @MainActor in
            let remaining = max(0, envelope.createdAt.addingTimeInterval(TermexShortcutRequestStore.requestExpiry).timeIntervalSinceNow)
            try? await Task.sleep(nanoseconds: UInt64((remaining + 0.5) * 1_000_000_000))
            if Task.isCancelled { return }
            let feedback = ShortcutFeedbackCenter.shared
            let store = TermexShortcutRequestStore()
            let stillWaiting = pendingShortcut?.id == envelope.id
            if stillWaiting {
                pendingShortcut = nil
                pendingAutoOpenServerID = nil
                pendingAutoOpenTask?.cancel()
                pendingAutoOpenTask = nil
            }
            if stillWaiting || store.discardActive(requestID: envelope.id) {
                feedback.show(.failure, "The shortcut request expired before it finished. Nothing was sent.", requestID: envelope.id)
            }
        }
    }

    private var sensitiveContentIsBlocked: Bool {
        appLock.isLocked || (appLock.isEnabled && scenePhase != .active)
    }

    private func consumeIncomingURLIfNeeded() {
        // Every window sees the link; one in the background must not take it.
        guard scenePhase == .active, !sensitiveContentIsBlocked else { return }
        guard let input = incomingURLRouter.consumePendingSSHInput(sceneID: sceneID) else { return }
        quickConnectError = nil
        // Incoming URLs go through the same checks as typed input.
        switch QuickConnectParser.evaluate(input) {
        case let .success(request):
            quickConnectInput = ""
            showingQuickConnect = false
            quickConnectDraft = QuickConnectDraft(request: request)
        case let .failure(error):
            quickConnectInput = QuickConnectParser.removingPassword(from: input)
            quickConnectError = error.errorDescription
            quickConnectDraft = nil
            showingQuickConnect = true
        }
    }

    /// The transfers of a server that is about to lose its last copy; another copy keeps them.
    private func transferEngineEnding(with server: ServerProfile) -> TransferEngine? {
        let serverID = server.id
        let modelID = server.persistentModelID
        guard !servers.contains(where: { $0.id == serverID && $0.persistentModelID != modelID }) else { return nil }
        return transferRegistry.engineList.first { $0.serverID == serverID.uuidString }
    }

    private func deletionMessage(for server: ServerProfile) -> String {
        let hasTransfers = transferEngineEnding(with: server)?.active.isEmpty == false
        let routeWarning = ServerGraphValidator.deletionWarning(for: server, in: servers).map { " \($0)" } ?? ""
        return "The saved server and its settings will be removed from Termex."
            + (hasTransfers ? " Its unfinished transfers will be cancelled." : "")
            + routeWarning
            + " This cannot be undone."
    }

    private func deleteServer(_ server: ServerProfile) {
        let serverID = server.id
        let modelID = server.persistentModelID
        let engine = transferEngineEnding(with: server)
        Task { @MainActor in
            // Before the records go: a queued file must not reach a server that was deleted, and a
            // running transfer still writes to its record.
            guard await engine?.cancelAllAndWait() ?? true else {
                serverDeletionError =
                    "A file transfer is still stopping. The server was not deleted. Wait a moment, then try again."
                return
            }
            do {
                let removedLastCopy = try AppDataMaintenance.deleteServer(
                    modelID, in: ModelContext(modelContext.container)
                )
                if removedLastCopy {
                    if let engine { transferRegistry.removeStoppedEngine(engine) }
                    SessionStore.shared.remove(serverID: serverID)
                }
            } catch {
                Log.general.error("Failed to delete server: \(error.localizedDescription, privacy: .private)")
                serverDeletionError = error.localizedDescription
            }
        }
    }

    private func resumeTransfersPausedInBackground() {
        for engine in transferRegistry.engineList where engine.isPausedByBackgroundExpiry {
            engine.retryResumableTransfersIfNetworkAvailable()
        }
    }

    private func deleteWorkplace(_ workplace: Workplace) {
        modelContext.delete(workplace)
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to delete workplace: \(error.localizedDescription, privacy: .private)")
            // Undo the pending delete so the row comes back.
            modelContext.rollback()
            rowActionError = "The workspace could not be deleted: \(error.localizedDescription)"
        }
    }

    private func resolvedServer(for serverID: UUID) -> ServerProfile? {
        if let server = servers.first(where: { $0.id == serverID }) {
            Log.sessionDebug("root resolved server from query id=\(serverID.uuidString)")
            return server
        }

        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate { $0.id == serverID },
            sortBy: ShortcutRecords.serverOrder
        )
        let fetched = try? modelContext.fetch(descriptor).first
        if fetched != nil {
            Log.sessionDebug("root resolved server from fetch id=\(serverID.uuidString)")
        } else {
            Log.sessionDebug("root failed to resolve server id=\(serverID.uuidString)")
        }
        return fetched
    }

    private func resolvedWorkplace(for workplaceID: UUID) -> Workplace? {
        if let workplace = workplaces.first(where: { $0.id == workplaceID }) {
            return workplace
        }

        let descriptor = FetchDescriptor<Workplace>(
            predicate: #Predicate { $0.id == workplaceID }
        )
        return try? modelContext.fetch(descriptor).first
    }

    private func schedulePendingAutoOpen() {
        guard let serverID = pendingAutoOpenServerID else { return }
        let envelope = pendingShortcut
        if sensitiveContentIsBlocked {
            if let envelope {
                ShortcutFeedbackCenter.shared.show(.progress, "Waiting for Termex to unlock…", requestID: envelope.id)
            }
            return
        }
        pendingAutoOpenTask?.cancel()
        pendingAutoOpenTask = Task { @MainActor in
            let feedback = ShortcutFeedbackCenter.shared
            for attempt in 0 ..< 20 {
                guard !Task.isCancelled, pendingAutoOpenServerID == serverID,
                      pendingShortcut?.id == envelope?.id else { return }
                if sensitiveContentIsBlocked {
                    pendingAutoOpenTask = nil
                    if let envelope {
                        feedback.show(.progress, "Waiting for Termex to unlock…", requestID: envelope.id)
                    }
                    return
                }
                let resolved = servers.first(where: { $0.id == serverID }) ?? resolvedServer(for: serverID)
                if let resolved {
                    Log.sessionDebug("root preparing pending auto-open server id=\(serverID.uuidString) attempt=\(attempt)")
                    routeServerCache[serverID] = resolved
                    pendingAutoOpenServerID = nil
                    pendingAutoOpenTask = nil
                    if let envelope {
                        pendingShortcut = nil
                        // Before navigating, so that the target terminal finds a snippet. Another window may have
                        // taken a newer request, which now decides what opens.
                        if !TermexShortcutRequestStore().handOver(envelope) {
                            shortcutExpiryTask?.cancel()
                            feedback.dismiss(requestID: envelope.id)
                            return
                        }
                        if envelope.request.snippetID != nil {
                            feedback.show(.progress, "Opening \(resolved.displayName)…", requestID: envelope.id)
                        } else {
                            shortcutExpiryTask?.cancel()
                            feedback.show(.success, "Opened \(resolved.displayName).", requestID: envelope.id)
                        }
                    }
                    // A terminal that this window shows already, full screen or in a workspace, takes the
                    // snippet where it is.
                    let takesSnippetInPlace = envelope?.request.snippetID != nil
                        && sessionStore.ownerScene(of: serverID) == sceneID
                    if !takesSnippetInPlace {
                        RootRoutePersistence.save(.server(serverID), scene: sceneID)
                        path = NavigationPath()
                        path.append(Route.server(serverID))
                    }
                    onAutoOpenConsumed?()
                    return
                }

                do {
                    try await Task.sleep(for: .milliseconds(100))
                } catch {
                    return
                }
            }
            // The lookup that replaced this one owns the task and the request now.
            guard !Task.isCancelled else { return }

            guard !Task.isCancelled, pendingAutoOpenServerID == serverID,
                  pendingShortcut?.id == envelope?.id else { return }
            Log.sessionDebug("root timed out waiting to auto-open server id=\(serverID.uuidString)")
            pendingAutoOpenTask = nil
            if let envelope, pendingShortcut?.id == envelope.id {
                pendingShortcut = nil
                pendingAutoOpenServerID = nil
                shortcutExpiryTask?.cancel()
                feedback.show(.failure, "The server for this shortcut could not be found. It may have been deleted. Nothing was sent.", requestID: envelope.id)
            }
        }
    }

    private func closeNavigationPath() {
        RootRoutePersistence.clear(scene: sceneID)
        path = NavigationPath()
    }

    /// A restored terminal connects as soon as it appears, so while App Lock is closed the
    /// restore waits for the unlock. A pending shortcut or new server takes its place.
    private func restoreLastRouteIfNeeded() {
        guard !didRestoreLastRoute, !sensitiveContentIsBlocked,
              pendingAutoOpenServerID == nil, !shouldDelayInitialRouteRestore
        else { return }
        didRestoreLastRoute = true
        restoreLastRoute()
    }

    private func restoreLastRoute() {
        let resumeTarget = sessionStore.launchResumeTarget(for: sceneID, validServers: servers)
        let persistedRoute = RootRoutePersistence.load(scene: sceneID)
        if RootRouteRestoreCoordinator.shouldRestoreResumeTarget(resumeTarget, over: persistedRoute) {
            restoreResumableSessions(target: resumeTarget)
            return
        }

        switch persistedRoute.kind {
        case .none:
            restoreResumableSessions(target: resumeTarget)
            return
        case .server:
            guard let serverID = persistedRoute.id,
                  servers.contains(where: { $0.id == serverID })
            else {
                RootRoutePersistence.clear(scene: sceneID)
                restoreResumableSessions(target: resumeTarget)
                return
            }
            path.append(Route.server(serverID))
        case .workplace:
            guard let workplaceID = persistedRoute.id,
                  resolvedWorkplace(for: workplaceID) != nil
            else {
                RootRoutePersistence.clear(scene: sceneID)
                restoreResumableSessions(target: resumeTarget)
                return
            }
            path.append(Route.workplace(workplaceID))
        case .workspace:
            let workspaceIDs = persistedRoute.serverIDs
            let servers = orderedServers(from: workspaceIDs)
            guard !servers.isEmpty else {
                RootRoutePersistence.clear(scene: sceneID)
                restoreResumableSessions(target: resumeTarget)
                return
            }

            if servers.count != workspaceIDs.count {
                let normalizedIDs = servers.map(\.id)
                RootRoutePersistence.save(.workspace(normalizedIDs), scene: sceneID)
            }
            path.append(Route.workspace(servers.map(\.id)))
        }
    }

    private var shouldDelayInitialRouteRestore: Bool {
        RootRouteRestoreCoordinator.shouldDelayInitialRouteRestore(
            hasServers: !servers.isEmpty,
            resumeTarget: SessionResumeStore.load(),
            route: RootRoutePersistence.load(scene: sceneID)
        )
    }

    /// Opens the sessions that are left to this window, or stays in the library, which lists them.
    private func restoreResumableSessions(target: ResumeTarget?) {
        guard let target else {
            RootRoutePersistence.clear(scene: sceneID)
            return
        }

        let resumableIDs = target.serverIDs
        if resumableIDs.count == 1, let serverID = target.primaryServerID ?? resumableIDs.first {
            RootRoutePersistence.save(.server(serverID), scene: sceneID)
            path.append(Route.server(serverID))
            return
        }

        RootRoutePersistence.save(.workspace(resumableIDs), scene: sceneID)
        path.append(Route.workspace(resumableIDs))
    }

    private func orderedServers(from ids: [UUID]) -> [ServerProfile] {
        guard !ids.isEmpty else { return [] }
        var serversByID: [UUID: ServerProfile] = [:]
        for server in servers {
            serversByID[server.id] = server
        }
        return ids.compactMap { serversByID[$0] }
    }
}

/// Finds the profile of a one-off session by its ID. The session, or the route that opens it,
/// owns the profile; the references here are weak, so it goes when they do, however they end.
struct OneOffServers {
    private struct Entry {
        weak var server: ServerProfile?
    }

    private var entries: [UUID: Entry] = [:]

    var count: Int { entries.count }

    subscript(id: UUID) -> ServerProfile? { entries[id]?.server }

    /// Also drops the entries whose profile is gone.
    mutating func insert(_ server: ServerProfile) {
        entries = entries.filter { $0.value.server != nil }
        entries[server.id] = Entry(server: server)
    }
}

extension TransferEngine {
    /// Paused when background time ran out, and not started again since. A running worker means
    /// that the queue moves on its own; a retry would then announce it as resuming.
    var isPausedByBackgroundExpiry: Bool {
        !isWorkerRunning && active.contains { $0.failureReason == "backgroundExpired" }
    }

    /// Cancels every transfer, paused ones included, and waits until the running one has let go
    /// of its file and record. Returns false if it did not in time.
    func cancelAllAndWait(timeout: TimeInterval = 5) async -> Bool {
        for record in active { cancel(recordID: record.id) }
        cancelAll()
        // With nothing queued, the new worker only waits for the stopped one.
        startQueuedTransfers()
        let deadline = Date().addingTimeInterval(timeout)
        while isWorkerRunning, Date() < deadline {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return !isWorkerRunning
    }
}

private struct ServerRouteView: View {
    @Environment(\.modelContext) private var modelContext

    let serverID: UUID
    let initialServer: ServerProfile?
    let closeNavigation: () -> Void

    @State private var server: ServerProfile?
    @State private var didExhaustLookup = false

    var body: some View {
        Group {
            if let server {
                TerminalScreen(server: server, closeNavigation: closeNavigation)
                    .onAppear {
                        Log.sessionDebug("server route loaded server id=\(serverID.uuidString)")
                    }
            } else if didExhaustLookup {
                ContentUnavailableView(
                    "Server Not Found",
                    systemImage: "exclamationmark.triangle",
                    description: Text("The requested server could not be loaded.")
                )
                .accessibilityIdentifier("serverRoute.notFound")
                .onAppear {
                    Log.sessionDebug("server route not found server id=\(serverID.uuidString)")
                }
            } else {
                ProgressView("Opening Server")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .accessibilityIdentifier("serverRoute.loading")
                    .onAppear {
                        Log.sessionDebug("server route loading server id=\(serverID.uuidString)")
                    }
                    .task(id: serverID) {
                        await loadServer()
                    }
            }
        }
    }

    @MainActor
    private func loadServer() async {
        if let initialServer {
            Log.sessionDebug("server route using initial server cache id=\(serverID.uuidString)")
            server = initialServer
            didExhaustLookup = false
            return
        }

        guard server == nil else { return }

        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate { $0.id == serverID },
            sortBy: ShortcutRecords.serverOrder
        )

        switch await ServerRouteLookup.run(fetch: { try? modelContext.fetch(descriptor).first }) {
        case let .found(resolved, attempt):
            Log.sessionDebug("server route resolved from fetch id=\(serverID.uuidString) attempt=\(attempt)")
            server = resolved
            didExhaustLookup = false
        case .notFound:
            Log.sessionDebug("server route exhausted lookup id=\(serverID.uuidString)")
            didExhaustLookup = true
        case .cancelled:
            Log.sessionDebug("server route lookup cancelled id=\(serverID.uuidString)")
        }
    }
}
