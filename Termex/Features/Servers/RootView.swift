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
    @Environment(SubscriptionManager.self) private var subscriptionManager

    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    @Query(sort: \KeyRecord.name) private var keys: [KeyRecord]
    @Query(sort: \Workplace.name) private var workplaces: [Workplace]
    private var sessionStore: SessionStore = .shared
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
    @State private var routeServerCache: [UUID: ServerProfile] = [:]
    @State private var showingDemoTerminal = false
    @State private var showingTransfersSheet = false
    @State private var showingQuickConnect = false
    @State private var showingTailnetImport = false
    @State private var quickConnectInput = ""
    @State private var quickConnectError: String?
    @State private var serverSearch = ""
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
                    if subscriptionManager.isDemoMode {
                        Section {
                            HStack(spacing: 10) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: TermexDesign.Icon.feature, weight: .semibold))
                                    .foregroundStyle(TermexDesign.Brand.accent)
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Demo Mode")
                                        .font(TermexDesign.Typography.rowTitle)
                                    Text("Sample data, live SSH disabled.")
                                        .font(TermexDesign.Typography.helper)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.vertical, 6)
                            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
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
                        .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 4, trailing: 16))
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
                                            warning: credentialIssueSummary(for: server)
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
                                NavigationLink {
                                    TerminalWorkspaceView(
                                        initialServers: getServers(for: workplace),
                                        workplaceBacked: true
                                    )
                                } label: {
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
                        if !servers.isEmpty {
                            RootServerSearchRow(text: $serverSearch)
                        }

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
                                                warning: credentialIssueSummary(for: server)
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
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("root.server.\(server.displayName)")

                                    Button {
                                        serverIDToEdit = server.id
                                    } label: {
                                        Image(systemName: "pencil")
                                            .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                            .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Edit \(server.displayName)")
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
                        Button {
                            path.append(Route.settings)
                        } label: {
                            HStack {
                                Label("Settings", systemImage: "gearshape")
                                Spacer(minLength: 0)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("root.settings")
                    }
                }
                .navigationTitle("Termex")
                .navigationBarTitleDisplayMode(.inline)
                .listSectionSpacing(.compact)
                .listStyle(.plain)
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
                    if !(transferRegistry.activeAcrossAllServers + TransferUITestFixtures.active).filter({ $0.state == .running }).isEmpty {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button {
                                showingTransfersSheet = true
                            } label: {
                                TransferToolbarBadge(registry: transferRegistry)
                            }
                            .buttonStyle(.plain)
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
                            TerminalWorkspaceView(
                                initialServers: getServers(for: workplace),
                                workplaceBacked: true,
                                workplaceID: workplace.id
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
            .alert("Quick Connect", isPresented: $showingQuickConnect) {
                TextField("user@host:port", text: $quickConnectInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Connect") {
                    handleQuickConnect()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text(quickConnectError ?? "Enter a saved-server target.")
            }
            if appLock.isEnabled, scenePhase != .active {
                PrivacyShieldOverlay()
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .scale(scale: 0.98)))
            }
            if appLock.isLocked {
                AppLockOverlay()
                    .transition(
                        .asymmetric(
                            insertion: .opacity.combined(with: .scale(scale: 0.96)),
                            removal: .opacity
                        )
                    )
            }
        }
        .animation(TermexDesign.Motion.standard, value: appLock.isLocked)
        .animation(TermexDesign.Motion.standard, value: scenePhase)
        .onAppear {
            #if DEBUG
            let args = ProcessInfo.processInfo.arguments
            if args.contains("-TERMEX_UI_TEST_OPEN_DEMO_TERMINAL") {
                showingDemoTerminal = true
            }
            if args.contains("-TERMEX_UI_TEST_OPEN_ADD_SERVER") {
                showingAddServer = true
            }
            if args.contains("-TERMEX_UI_TEST_OPEN_TRANSFERS") {
                showingTransfersSheet = true
            }
            if args.contains("-TERMEX_UI_TEST_OPEN_SETTINGS") {
                showingSettingsForTest = true
            }
            #endif
            consumeShortcutRequestIfNeeded()
            Task {
                await TermexLiveActivityController.shared.adoptOrEndOrphans()
            }
            scheduleLiveActivityUpdate()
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
                appLock.applicationDidEnterBackground()
                sessionStore.applicationDidEnterBackground()
                TransferEngineRegistry.shared.livenessGuard.handleAppDidEnterBackground()
            case .active:
                appLock.applicationDidBecomeActive()
                TransferEngineRegistry.shared.livenessGuard.handleAppWillEnterForeground()
                if !appLock.isLocked {
                    sessionStore.applicationDidBecomeActive(using: modelContext)
                }
                consumeShortcutRequestIfNeeded()
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .onChange(of: appLock.isLocked) { wasLocked, isLocked in
            guard wasLocked, !isLocked, scenePhase == .active else { return }
            sessionStore.applicationDidBecomeActive(using: modelContext)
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
        .onChange(of: activeSessionCount) { _, _ in
            scheduleLiveActivityUpdate()
        }
        .onChange(of: runningTransferCount) { _, _ in
            scheduleLiveActivityUpdate()
        }
        .onChange(of: transferProgressFingerprint) { _, _ in
            scheduleLiveActivityUpdate()
        }
        .onChange(of: incomingURLRouter.pendingSSHInput) { _, value in
            guard let value else { return }
            incomingURLRouter.pendingSSHInput = nil
            quickConnectInput = value
            quickConnectError = nil
            showingQuickConnect = true
        }
    }

    private func openServer(_ server: ServerProfile) {
        routeServerCache[server.id] = server
        RootRoutePersistence.save(.server(server.id))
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
        (transferRegistry.activeAcrossAllServers + TransferUITestFixtures.active)
            .filter { $0.state == .running }
            .count
    }

    private var liveActivityServerName: String? {
        let names = servers
            .filter { sessionStore.isConnected(serverID: $0.id) }
            .map(\.displayName)
        guard let first = names.first else { return nil }
        return names.count == 1 ? first : "\(first) + \(names.count - 1)"
    }

    private func scheduleLiveActivityUpdate() {
        let running = (transferRegistry.activeAcrossAllServers + TransferUITestFixtures.active)
            .first { $0.state == .running }
        let snapshot = TermexActivitySnapshot(
            activeSessions: activeSessionCount,
            runningTransfers: runningTransferCount,
            latestRenderHealth: nil,
            activeServerName: liveActivityServerName,
            transferFileName: running.map { URL(fileURLWithPath: $0.remotePath).lastPathComponent },
            transferBytesTransferred: running?.bytesTransferred,
            transferBytesTotal: running?.bytesTotal,
            transferDirection: running.map { $0.kind == .upload ? "up" : "down" }
        )
        Task {
            await TermexLiveActivityController.shared.update(snapshot: snapshot)
        }
    }

    /// Coarse 5 MB buckets: enough granularity for the Live Activity progress
    /// bar without burning its update budget on every progress emission.
    private var transferProgressFingerprint: Int64 {
        let running = transferRegistry.activeAcrossAllServers.first { $0.state == .running }
        guard let running else { return -1 }
        return running.bytesTransferred / (5 * 1024 * 1024)
    }

    private var credentialIssueCount: Int {
        servers.filter { credentialIssueSummary(for: $0) != nil }.count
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

    /// Free-tier gate for adding a saved server.
    private func requestAddServer() {
        if subscriptionManager.canAddServer(currentServerCount: servers.count) {
            showingAddServer = true
        } else {
            PaywallPresenter.shared.requestUpgrade(for: .unlimitedServers)
        }
    }

    private func handleQuickConnect() {
        quickConnectError = nil
        guard let request = QuickConnectParser.parse(quickConnectInput),
              let username = request.username
        else {
            quickConnectError = "Use user@host or user@host:port."
            showingQuickConnect = true
            return
        }

        let port = request.port ?? 22
        if let existing = servers.first(where: {
            $0.hostname == request.hostname && $0.username == username && $0.port == port
        }) {
            quickConnectInput = ""
            openServer(existing)
            return
        }

        // Quick Connect creates a saved server, so it counts against the limit.
        guard subscriptionManager.canAddServer(currentServerCount: servers.count) else {
            quickConnectInput = ""
            showingQuickConnect = false
            PaywallPresenter.shared.requestUpgrade(for: .unlimitedServers)
            return
        }

        let server = ServerProfile(
            name: request.hostname,
            hostname: request.hostname,
            port: port,
            username: username,
            authModeRaw: AuthMode.auto.rawValue
        )
        modelContext.insert(server)
        do {
            try modelContext.save()
            quickConnectInput = ""
            routeServerCache[server.id] = server
            RootRoutePersistence.save(.server(server.id))
            path.append(Route.server(server.id))
        } catch {
            quickConnectError = "Could not save quick connect target."
            showingQuickConnect = true
        }
    }

    private func consumeShortcutRequestIfNeeded() {
        guard let serverID = TermexShortcutRequestStore.consumePendingServerID() else { return }
        pendingAutoOpenServerID = serverID
        didRestoreLastRoute = true
        schedulePendingAutoOpen()
    }

    private func deleteServer(_ server: ServerProfile) {
        do {
            let allServers = try modelContext.fetch(FetchDescriptor<ServerProfile>())
            let workplaces = try modelContext.fetch(FetchDescriptor<Workplace>())

            SessionStore.shared.remove(serverID: server.id)
            for id in SecretInventory.forServer(server, keys: []).ownedSecretIDs {
                LocalSecureStore.delete(id: id)
            }

            for candidate in allServers where candidate.id != server.id {
                _ = candidate.clearJumpHost(matching: server.id)
            }

            for workplace in workplaces {
                _ = workplace.removeServerID(server.id)
            }

            try AppDataMaintenance.deleteTransferRecords(for: server.id, in: modelContext)
            modelContext.delete(server)
            try modelContext.save()
        } catch {
            Log.general.error("Failed to delete server: \(error.localizedDescription, privacy: .private)")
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
        pendingAutoOpenTask?.cancel()
        pendingAutoOpenTask = Task { @MainActor in
            for attempt in 0 ..< 20 {
                if Task.isCancelled { return }

                let resolved = servers.first(where: { $0.id == serverID }) ?? resolvedServer(for: serverID)
                if let resolved {
                    Log.sessionDebug("root preparing pending auto-open server id=\(serverID.uuidString) attempt=\(attempt)")
                    routeServerCache[serverID] = resolved
                    pendingAutoOpenServerID = nil
                    pendingAutoOpenTask = nil
                    RootRoutePersistence.save(.server(serverID))
                    path = NavigationPath()
                    path.append(Route.server(serverID))
                    onAutoOpenConsumed?()
                    return
                }

                try? await Task.sleep(nanoseconds: 100_000_000)
            }

            Log.sessionDebug("root timed out waiting to auto-open server id=\(serverID.uuidString)")
            pendingAutoOpenTask = nil
        }
    }

    private func getServers(for workplace: Workplace) -> [ServerProfile] {
        let ids = Set(workplace.serverIDs)
        return servers.filter { ids.contains($0.id) }
    }

    private func closeNavigationPath() {
        RootRoutePersistence.clear()
        path = NavigationPath()
    }

    private func credentialIssueSummary(for server: ServerProfile) -> String? {
        CredentialHealth.check(server: server, keys: keys)?.summary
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
        let persistedRoute = RootRoutePersistence.load()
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
                RootRoutePersistence.clear()
                restoreResumableSessionsIfNeeded(target: resumeTarget)
                return
            }
            path.append(Route.server(serverID))
        case .workplace:
            guard let workplaceID = persistedRoute.id,
                  workplaces.contains(where: { $0.id == workplaceID })
            else {
                RootRoutePersistence.clear()
                restoreResumableSessionsIfNeeded(target: resumeTarget)
                return
            }
            path.append(Route.workplace(workplaceID))
        case .workspace:
            let workspaceIDs = persistedRoute.serverIDs
            let servers = orderedServers(from: workspaceIDs)
            guard !servers.isEmpty else {
                RootRoutePersistence.clear()
                restoreResumableSessionsIfNeeded(target: resumeTarget)
                return
            }

            if servers.count != workspaceIDs.count {
                let normalizedIDs = servers.map(\.id)
                RootRoutePersistence.save(.workspace(normalizedIDs))
            }
            path.append(Route.workspace(servers.map(\.id)))
        }
    }

    private var shouldDelayInitialRouteRestore: Bool {
        RootRouteRestoreCoordinator.shouldDelayInitialRouteRestore(
            hasServers: !servers.isEmpty,
            resumeTarget: SessionResumeStore.load(),
            route: RootRoutePersistence.load()
        )
    }

    private func restoreResumableSessionsIfNeeded(target: ResumeTarget? = nil) {
        guard let target = target ?? sessionStore.persistedResumeTarget(validServers: servers) else {
            RootRoutePersistence.clear()
            return
        }

        let resumableIDs = target.serverIDs
        if resumableIDs.count == 1, let serverID = target.primaryServerID ?? resumableIDs.first {
            RootRoutePersistence.save(.server(serverID))
            path.append(Route.server(serverID))
            return
        }

        RootRoutePersistence.save(.workspace(resumableIDs))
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

private struct RootServerSearchRow: View {
    @Binding var text: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            TextField("Search servers", text: $text)
                .font(TermexDesign.Typography.body)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
        }
        .accessibilityIdentifier("root.serverSearch")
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

private struct PrivacyShieldOverlay: View {
    var body: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()

            Image(systemName: "lock.fill")
                .font(.system(size: TermexDesign.Icon.feature, weight: .semibold))
                .foregroundStyle(.secondary)
        }
    }
}

private struct AppLockOverlay: View {
    @Bindable private var appLock = AppLockCoordinator.shared

    var body: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()

            VStack(spacing: 18) {
                Image(systemName: "lock.fill")
                    .font(.system(size: TermexDesign.Icon.emptyState, weight: .semibold))
                Text("Termex Locked")
                    .font(TermexDesign.Typography.display)
                Text("Unlock with \(appLock.biometryName) or your device passcode to return to your sessions.")
                    .font(TermexDesign.Typography.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if let error = appLock.lastErrorMessage {
                    Text(error)
                        .font(TermexDesign.Typography.helper)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Button(appLock.isAuthenticating ? "Unlocking" : "Unlock") {
                    Task {
                        await appLock.authenticateIfNeeded()
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(appLock.isAuthenticating)
            }
            .padding(24)
            .frame(maxWidth: 360)
        }
    }
}
