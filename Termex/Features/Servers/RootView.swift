import AppIntents
import os
import SwiftData
import SwiftUI

struct RootView: View {
    private enum Route: Hashable {
        case server(UUID)
        case workplace(UUID)
        case workspace([UUID])
        case settings
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModeManager.self) private var appModeManager

    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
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
    @State private var showingQuickConnect = false
    @State private var showingTailnetImport = false
    @State private var quickConnectInput = ""
    @State private var quickConnectError: String?
    @State private var quickConnectDraft: QuickConnectDraft?
    @State private var serverDeletionError: String?
    @State private var serverSearch = ""
    @State private var credentialHealth = CredentialHealthStore()
    #if DEBUG
    @State private var showingSettingsForTest = false
    #endif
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

                    Section {
                        DashboardHeroView(
                            metrics: [
                                .init(title: "Active", value: activeSessionCount, systemImage: "bolt.horizontal.fill", tint: .green, emphasizeWhenNonZero: true),
                                .init(title: "Servers", value: servers.count, systemImage: "server.rack", tint: TermexDesign.Brand.accent, emphasizeWhenNonZero: false),
                                .init(title: "Transfers", value: runningTransferCount, systemImage: "arrow.up.arrow.down", tint: TermexDesign.Brand.accent, emphasizeWhenNonZero: true),
                                .init(title: "Issues", value: credentialIssueCount, systemImage: "exclamationmark.triangle.fill", tint: .orange, emphasizeWhenNonZero: true),
                            ]
                        )
                    }

                    Section("Connect") {
                        Button {
                            showingQuickConnect = true
                        } label: {
                            Label("Quick Connect", systemImage: "bolt.fill")
                        }
                        .accessibilityIdentifier("root.quickConnect")

                        Button {
                            requestAddServer()
                        } label: {
                            Label("Add Server", systemImage: "server.rack")
                        }
                        .accessibilityIdentifier("root.addServer.inline")

                        NavigationLink {
                            SSHConfigHostsView()
                        } label: {
                            Label("SSH Config", systemImage: "doc.text.magnifyingglass")
                        }
                        .accessibilityIdentifier("root.sshConfig.inline")

                        NavigationLink {
                            SharedServersView()
                        } label: {
                            Label("Shared Servers", systemImage: "person.2")
                        }
                        .accessibilityIdentifier("root.sharedServers")

                        Button {
                            showingTailnetImport = true
                        } label: {
                            Label("Import Tailnet", systemImage: "point.3.connected.trianglepath.dotted")
                        }
                        .accessibilityIdentifier("root.importTailnet")
                    }

                    let activeSessions = servers.filter { sessionStore.isConnected(serverID: $0.id) }
                    if !activeSessions.isEmpty {
                        Section("Active Sessions") {
                            ForEach(activeSessions) { server in
                                NavigationLink {
                                    TerminalScreen(server: server)
                                } label: {
                                    HStack(spacing: 10) {
                                        TermexStatusDot(
                                            color: sessionStatusColor(for: server),
                                            isPending: sessionIsPending(for: server)
                                        )
                                        TermexRowLabel(
                                            server.displayName,
                                            subtitle: "\(server.username)@\(server.hostname):\(server.port)",
                                            warning: credentialHealth.summary(for: server)
                                        )
                                    }
                                }
                                .swipeActions(edge: .trailing) {
                                    Button(role: .destructive) {
                                        SessionStore.shared.remove(serverID: server.id)
                                    } label: {
                                        Label("Disconnect", systemImage: "xmark")
                                    }
                                }
                            }
                        }
                    }
                    Section("Sessions") {
                        NavigationLink {
                            TerminalWorkspaceView()
                        } label: {
                            Label("Multi-Terminal", systemImage: "rectangle.split.2x2")
                        }

                        if !workplaces.isEmpty {
                            ForEach(workplaces) { workplace in
                                NavigationLink(value: Route.workplace(workplace.id)) {
                                    TermexRowLabel(workplace.name, subtitle: "\(workplace.serverIDs.count) servers")
                                }
                                .swipeActions(edge: .leading) {
                                    Button {
                                        workplaceToEdit = workplace
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                    .tint(.blue)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        deleteWorkplace(workplace)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }

                    Section("Servers") {
                        if servers.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Add a server to start a session.")
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 12) {
                                    Button {
                                        requestAddServer()
                                    } label: {
                                        Label("Add Server", systemImage: "server.rack")
                                            .font(TermexDesign.Typography.action)
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("root.empty.addServer")

                                    Button {
                                        showingQuickConnect = true
                                    } label: {
                                        Label("Quick Connect", systemImage: "terminal")
                                            .font(TermexDesign.Typography.action)
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("root.empty.quickConnect")
                                }

                                NavigationLink {
                                    SSHConfigHostsView()
                                } label: {
                                    Label("Import from ~/.ssh/config", systemImage: "doc.text.magnifyingglass")
                                        .font(TermexDesign.Typography.helper)
                                }
                                .accessibilityIdentifier("root.empty.importConfig")
                            }
                            .padding(.vertical, 4)
                        } else if filteredServers.isEmpty {
                            ContentUnavailableView.search(text: serverSearch)
                        } else {
                            ForEach(filteredServers) { server in
                                HStack(spacing: 10) {
                                    Button {
                                        openServer(server)
                                    } label: {
                                        HStack(spacing: 10) {
                                            TermexStatusDot(
                                                color: sessionStatusColor(for: server),
                                                isPending: sessionIsPending(for: server)
                                            )
                                            TermexRowLabel(
                                                server.displayName,
                                                subtitle: "\(server.username)@\(server.hostname):\(server.port)",
                                                warning: credentialHealth.summary(for: server)
                                            )
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            if server.isFavorite {
                                                Image(systemName: "star.fill")
                                                    .font(TermexDesign.Typography.chromeMeta)
                                                    .foregroundStyle(.yellow)
                                                    .accessibilityLabel("Pinned")
                                            }
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("root.server.\(server.displayName)")

                                    Button {
                                        serverIDToEdit = server.id
                                    } label: {
                                        Label("Edit \(server.displayName)", systemImage: "pencil")
                                            .labelStyle(.iconOnly)
                                            .foregroundStyle(.secondary)
                                            .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("root.server.\(server.displayName).edit")
                                }
                                .contextMenu {
                                    Button {
                                        toggleFavorite(server)
                                    } label: {
                                        Label(server.isFavorite ? "Unpin" : "Pin",
                                              systemImage: server.isFavorite ? "star.slash" : "star")
                                    }
                                    Button {
                                        serverIDToEdit = server.id
                                    } label: {
                                        Label("Edit Server", systemImage: "pencil")
                                    }
                                    Button {
                                        SessionStore.shared.remove(serverID: server.id)
                                    } label: {
                                        Label("Disconnect Server", systemImage: "xmark")
                                    }
                                    Button(role: .destructive) {
                                        deleteServer(server)
                                    } label: {
                                        Label("Delete Server", systemImage: "trash")
                                    }
                                }
                                .swipeActions(edge: .leading) {
                                    Button {
                                        toggleFavorite(server)
                                    } label: {
                                        Label(server.isFavorite ? "Unpin" : "Pin",
                                              systemImage: server.isFavorite ? "star.slash" : "star")
                                    }
                                    .tint(.yellow)
                                    Button {
                                        serverIDToEdit = server.id
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                    .tint(.blue)
                                    Button {
                                        SessionStore.shared.remove(serverID: server.id)
                                    } label: {
                                        Label("Disconnect", systemImage: "xmark")
                                    }
                                    .tint(.orange)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        deleteServer(server)
                                    } label: {
                                        Label("Delete", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }

                    Section("Tools") {
                        #if DEBUG
                            if UITestBootstrap.isEnabled {
                                Button("Demo Terminal") {
                                    showingDemoTerminal = true
                                }
                                .accessibilityIdentifier("root.demoTerminal")
                            }
                        #endif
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

                    if UITestBootstrap.isEnabled {
                        Section("UI Testing") {
                            Button("Open Demo Terminal") {
                                showingDemoTerminal = true
                            }
                            .accessibilityIdentifier("root.openDemoTerminal")
                        }
                    }

                    Section {
                        NavigationLink(value: Route.settings) {
                            Label("Settings", systemImage: "gearshape")
                        }
                        .accessibilityIdentifier("root.settings")
                    }
                }
                .navigationTitle("Termex")
                .toolbarTitleDisplayMode(.inlineLarge)
                .listStyle(.insetGrouped)
                .searchable(text: $serverSearch, prompt: "Search servers")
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
                                Label("Add Workplace", systemImage: "folder")
                            }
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
                                workplaceIDs: workplace.serverIDs
                            )
                            TerminalWorkspaceView(
                                workplaceBacked: true,
                                workplaceID: workplace.id,
                                initialMemberIDs: members,
                                initialFocusedPaneID: savedForThis
                                    ? WorkplaceMembers.retainedFocus(saved.focusedPaneID, members: members)
                                    : nil
                            )
                        } else {
                            ContentUnavailableView(
                                "Workplace Not Found",
                                systemImage: "exclamationmark.triangle",
                                description: Text("The workplace could not be loaded.")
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
                    case .settings:
                        SettingsView()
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
            #if DEBUG
            .sheet(isPresented: $showingSettingsForTest) {
                NavigationStack { SettingsView() }
            }
            #endif
            .fullScreenCover(isPresented: $showingTransfersSheet) {
                TransfersSheet(registry: transferRegistry)
            }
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
        .environment(\.termexSceneID, sceneID)
        .background {
            SceneSessionReader { identifier in
                sessionStore.registerScene(id: sceneID, sessionIdentifier: identifier)
            }
        }
        .animation(TermexDesign.Motion.standard, value: appLock.isLocked)
        .animation(TermexDesign.Motion.standard, value: scenePhase)
        .onAppear {
            let isNewScene = storedSceneID.isEmpty
            if isNewScene { storedSceneID = fallbackSceneID }
            if scenePhase == .active { sessionStore.noteSceneActive(sceneID) }
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if !sensitiveContentIsBlocked, args.contains("-TERMEX_UI_TEST_OPEN_DEMO_TERMINAL") {
                showingDemoTerminal = true
            }
            if !sensitiveContentIsBlocked, args.contains("-TERMEX_UI_TEST_OPEN_ADD_SERVER") {
                showingAddServer = true
            }
            if !sensitiveContentIsBlocked, args.contains("-TERMEX_UI_TEST_OPEN_TRANSFERS") {
                showingTransfersSheet = true
            }
            if !sensitiveContentIsBlocked, args.contains("-TERMEX_UI_TEST_OPEN_SETTINGS") {
                showingSettingsForTest = true
            }
            #endif
            try? AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(modelContext.container))
            consumeIncomingURLIfNeeded()
            if !sensitiveContentIsBlocked {
                consumeShortcutRequestIfNeeded()
            }
            Task {
                await TermexLiveActivityController.shared.adoptOrEndOrphans()
            }
            scheduleLiveActivityUpdate()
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

            guard !shouldDelayInitialRouteRestore else { return }
            restoreLastRoute()
            didRestoreLastRoute = true
        }
        .onChange(of: sensitiveContentIsBlocked) { _, blocked in
            if !blocked {
                consumeShortcutRequestIfNeeded()
                schedulePendingAutoOpen()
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
            if !didRestoreLastRoute, !servers.isEmpty, pendingAutoOpenServerID == nil {
                restoreLastRoute()
                didRestoreLastRoute = true
            }
            schedulePendingAutoOpen()
            // Keep Siri's recognized server names current after adds/removes.
            TermexShortcuts.updateAppShortcutParameters()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                sessionStore.sceneDidEnterBackground(sceneID)
                TransferEngineRegistry.shared.livenessGuard.handleAppDidEnterBackground()
            case .active:
                TermexTelemetry.sceneBecameActive()
                if !AppModeManager.isDemoModeEnabled() { TermexTelemetry.recordSetup(authModes: servers.map(\.authModeRaw)) }
                try? AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(modelContext.container))
                TransferEngineRegistry.shared.livenessGuard.handleAppWillEnterForeground()
                if !appLock.isLocked {
                    sessionStore.sceneDidBecomeActive(sceneID, using: modelContext)
                    consumeIncomingURLIfNeeded()
                    consumeShortcutRequestIfNeeded()
                }
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .onChange(of: appLock.isLocked) { wasLocked, isLocked in
            guard wasLocked, !isLocked, scenePhase == .active else { return }
            try? AppDataMaintenance.retryDeletedServerSecretCleanup(in: ModelContext(modelContext.container))
            sessionStore.sceneDidBecomeActive(sceneID, using: modelContext)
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
        .onChange(of: liveActivitySnapshot.updateKey) { _, _ in
            scheduleLiveActivityUpdate()
        }
        .task {
            // Re-assert fresh evidence well inside the 120 s stale window
            // while the app is alive; if the app is suspended this stops and
            // the activity goes stale instead of claiming live state.
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                if Task.isCancelled { break }
                scheduleLiveActivityUpdate()
            }
        }
        .onChange(of: incomingURLRouter.pendingSSHInput) { _, value in
            guard value != nil else { return }
            consumeIncomingURLIfNeeded()
        }
    }

    private func openServer(_ server: ServerProfile) {
        routeServerCache[server.id] = server
        RootRoutePersistence.save(.server(server.id), scene: sceneID)
        path.append(Route.server(server.id))
    }

    private var filteredServers: [ServerProfile] {
        ServerListOrdering.ordered(
            servers,
            sort: ServerListSortKey(rawValue: serverSortRaw) ?? .name,
            search: serverSearch,
            lastConnected: { LastConnectedStore.shared.date(for: $0.id) }
        )
    }

    private func toggleFavorite(_ server: ServerProfile) {
        server.isFavorite.toggle()
        try? modelContext.save()
    }

    private var activeSessionCount: Int {
        servers.filter { sessionStore.isConnected(serverID: $0.id) }.count
    }

    private var runningTransferCount: Int {
        transferRegistry.inProgressTransfers.count
            + TransferClassification.inProgress(TransferUITestFixtures.active).count
    }

    private var liveActivitySnapshot: TermexActivitySnapshot {
        let transfers: [TermexActivityTransfer] = (transferRegistry.activeAcrossAllServers + TransferUITestFixtures.active)
            .compactMap { record in
                let phase: TermexActivityTransfer.Phase
                switch record.state {
                case .running: phase = .running
                case .retrying: phase = .retrying
                default: return nil
                }
                return TermexActivityTransfer(
                    id: record.id.uuidString,
                    phase: phase,
                    isUpload: record.kind == .upload,
                    bytesTransferred: record.bytesTransferred,
                    bytesTotal: record.bytesTotal
                )
            }
        return TermexActivitySnapshot(activeSessions: activeSessionCount, transfers: transfers)
    }

    private func scheduleLiveActivityUpdate() {
        let snapshot = liveActivitySnapshot
        Task {
            await TermexLiveActivityController.shared.update(snapshot: snapshot)
        }
    }

    private var credentialIssueCount: Int {
        credentialHealth.issueCount
    }

    private func refreshCredentialHealth() {
        credentialHealth.refresh(servers: servers, keys: keys)
    }

    private func dashboardMetric(_ title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: systemImage)
                .font(TermexDesign.Typography.badge)
                .foregroundStyle(.secondary)
            Text(value)
                .font(TermexDesign.Typography.rowTitle.monospacedDigit())
            Text(title)
                .font(TermexDesign.Typography.chromeMeta)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value)")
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
            quickConnectError = error.errorDescription
            showingQuickConnect = true
        }
    }

    /// One-off session: the profile is never inserted into the model context, so it
    /// is not in the library and is not offered for route restoration.
    private func connectOnce(to target: QuickConnectTarget) {
        let server = ServerProfile(
            name: target.hostname,
            hostname: target.hostname,
            port: target.port,
            username: target.username,
            authModeRaw: AuthMode.auto.rawValue
        )
        routeServerCache[server.id] = server
        path.append(Route.server(server.id))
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
        guard !sensitiveContentIsBlocked else { return }
        guard let input = incomingURLRouter.consumePendingSSHInput() else { return }
        quickConnectError = nil
        // Incoming URLs go through the same checks as typed input.
        switch QuickConnectParser.evaluate(input) {
        case let .success(request):
            quickConnectInput = ""
            showingQuickConnect = false
            quickConnectDraft = QuickConnectDraft(request: request)
        case let .failure(error):
            quickConnectInput = input
            quickConnectError = error.errorDescription
            quickConnectDraft = nil
            showingQuickConnect = true
        }
    }

    private func deleteServer(_ server: ServerProfile) {
        let serverID = server.id
        let deletionContext = ModelContext(modelContext.container)
        do {
            let removedLastCopy = try AppDataMaintenance.deleteServer(server.persistentModelID, in: deletionContext)
            if removedLastCopy {
                SessionStore.shared.remove(serverID: serverID)
            }
        } catch {
            Log.general.error("Failed to delete server: \(error.localizedDescription, privacy: .private)")
            serverDeletionError = error.localizedDescription
        }
    }

    private func deleteWorkplace(_ workplace: Workplace) {
        modelContext.delete(workplace)
        do {
            try modelContext.save()
        } catch {
            Log.general.error("Failed to delete workplace: \(error.localizedDescription, privacy: .private)")
        }
    }

    private func resolvedServer(for serverID: UUID) -> ServerProfile? {
        if let server = servers.first(where: { $0.id == serverID }) {
            Log.sessionDebug("root resolved server from query id=\(serverID.uuidString) name=\(server.displayName)")
            return server
        }

        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate { $0.id == serverID }
        )
        let fetched = try? modelContext.fetch(descriptor).first
        if let fetched {
            Log.sessionDebug("root resolved server from fetch id=\(serverID.uuidString) name=\(fetched.displayName)")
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
                if Task.isCancelled { return }
                if sensitiveContentIsBlocked {
                    pendingAutoOpenTask = nil
                    if let envelope {
                        feedback.show(.progress, "Waiting for Termex to unlock…", requestID: envelope.id)
                    }
                    return
                }
                // Superseded or expired while waiting: stop quietly, the newer
                // request or the expiry watcher reports.
                if let envelope, pendingShortcut?.id != envelope.id { return }

                let resolved = servers.first(where: { $0.id == serverID }) ?? resolvedServer(for: serverID)
                if let resolved {
                    Log.sessionDebug("root preparing pending auto-open server id=\(serverID.uuidString) attempt=\(attempt)")
                    routeServerCache[serverID] = resolved
                    pendingAutoOpenServerID = nil
                    pendingAutoOpenTask = nil
                    if let envelope {
                        pendingShortcut = nil
                        if envelope.request.snippetID != nil {
                            // Hand over before navigating so the target terminal finds it.
                            TermexShortcutRequestStore().activate(envelope)
                            feedback.show(.progress, "Opening \(resolved.displayName)…", requestID: envelope.id)
                        } else {
                            shortcutExpiryTask?.cancel()
                            feedback.show(.success, "Opened \(resolved.displayName).", requestID: envelope.id)
                        }
                    }
                    RootRoutePersistence.save(.server(serverID), scene: sceneID)
                    path = NavigationPath()
                    path.append(Route.server(serverID))
                    onAutoOpenConsumed?()
                    return
                }

                try? await Task.sleep(nanoseconds: 100_000_000)
            }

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

    private func sessionStatusColor(for server: ServerProfile) -> Color {
        sessionStore.isConnected(serverID: server.id) ? .green : .clear
    }

    private func sessionIsPending(for server: ServerProfile) -> Bool {
        // Active Sessions section only renders connected servers; the Servers
        // section uses .clear when not connected so the dot is invisible. We
        // never pulse from this list — the per-session pulse lives on the
        // terminal pane status dot.
        false
    }

    private func restoreLastRoute() {
        let resumeTarget = sessionStore.persistedResumeTarget(validServers: servers)
        let persistedRoute = RootRoutePersistence.load(scene: sceneID)
        if RootRouteRestoreCoordinator.shouldRestoreResumeTarget(resumeTarget, over: persistedRoute) {
            restoreResumableSessionsIfNeeded(target: resumeTarget)
            return
        }

        switch persistedRoute.kind {
        case .none:
            restoreResumableSessionsIfNeeded(target: resumeTarget)
            return
        case .server:
            guard let serverID = persistedRoute.id,
                  servers.contains(where: { $0.id == serverID })
            else {
                RootRoutePersistence.clear(scene: sceneID)
                restoreResumableSessionsIfNeeded(target: resumeTarget)
                return
            }
            path.append(Route.server(serverID))
        case .workplace:
            guard let workplaceID = persistedRoute.id,
                  resolvedWorkplace(for: workplaceID) != nil
            else {
                RootRoutePersistence.clear(scene: sceneID)
                restoreResumableSessionsIfNeeded(target: resumeTarget)
                return
            }
            path.append(Route.workplace(workplaceID))
        case .workspace:
            let workspaceIDs = persistedRoute.serverIDs
            let servers = orderedServers(from: workspaceIDs)
            guard !servers.isEmpty else {
                RootRoutePersistence.clear(scene: sceneID)
                restoreResumableSessionsIfNeeded(target: resumeTarget)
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

    private func restoreResumableSessionsIfNeeded(target: ResumeTarget? = nil) {
        guard let target = target ?? sessionStore.persistedResumeTarget(validServers: servers) else {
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
                        Log.sessionDebug("server route loaded server id=\(serverID.uuidString) name=\(server.displayName)")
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
            Log.sessionDebug("server route using initial server cache id=\(serverID.uuidString) name=\(initialServer.displayName)")
            server = initialServer
            didExhaustLookup = false
            return
        }

        guard server == nil else { return }

        let descriptor = FetchDescriptor<ServerProfile>(
            predicate: #Predicate { $0.id == serverID }
        )

        for attempt in 0 ..< 20 {
            if let resolved = try? modelContext.fetch(descriptor).first {
                Log.sessionDebug("server route resolved from fetch id=\(serverID.uuidString) attempt=\(attempt) name=\(resolved.displayName)")
                server = resolved
                didExhaustLookup = false
                return
            }

            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        Log.sessionDebug("server route exhausted lookup id=\(serverID.uuidString)")
        didExhaustLookup = true
    }
}
