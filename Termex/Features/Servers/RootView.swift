import os
import SwiftData
import SwiftUI

struct RootView: View {
    private enum Route: Hashable {
        case server(UUID)
        case workplace(UUID)
        case workspace([UUID])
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
    @StateObject private var transferRegistry = TransferEngineRegistry.shared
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
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Demo Mode Enabled", systemImage: "sparkles")
                                    .font(.headline)
                                Text("Explore Termex with sample data. Live SSH sessions are disabled.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.vertical, 4)
                        }
                    }

                    Section("Dashboard") {
                        HStack(spacing: 14) {
                            dashboardMetric("Active", value: "\(activeSessionCount)", systemImage: "bolt.horizontal")
                            dashboardMetric("Servers", value: "\(servers.count)", systemImage: "server.rack")
                            dashboardMetric("Transfers", value: "\(runningTransferCount)", systemImage: "arrow.up.arrow.down")
                            dashboardMetric("Issues", value: "\(credentialIssueCount)", systemImage: "exclamationmark.triangle")
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)

                        Button {
                            showingQuickConnect = true
                        } label: {
                            Label("Quick Connect", systemImage: "terminal")
                        }
                        .accessibilityIdentifier("root.quickConnect")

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
                                        Label("Disconnect", systemImage: "xmark.circle")
                                    }
                                }
                            }
                        }
                    }
                    Section("Workspace") {
                        NavigationLink("Multi-Terminal") {
                            TerminalWorkspaceView()
                        }
                    }

                    Section("Workplaces") {
                        if workplaces.isEmpty {
                            Text("Create a workplace to group servers.")
                                .foregroundStyle(.secondary)
                        } else {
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
                        if servers.isEmpty {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("Add a server to start a session.")
                                    .foregroundStyle(.secondary)
                                HStack(spacing: 12) {
                                    Button {
                                        showingAddServer = true
                                    } label: {
                                        Label("Add Server", systemImage: "server.rack")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("root.empty.addServer")

                                    Button {
                                        showingQuickConnect = true
                                    } label: {
                                        Label("Quick Connect", systemImage: "terminal")
                                            .font(.subheadline.weight(.semibold))
                                    }
                                    .buttonStyle(.borderless)
                                    .accessibilityIdentifier("root.empty.quickConnect")
                                }

                                NavigationLink {
                                    SSHConfigHostsView()
                                } label: {
                                    Label("Import from ~/.ssh/config", systemImage: "doc.text.magnifyingglass")
                                        .font(.footnote)
                                }
                                .accessibilityIdentifier("root.empty.importConfig")
                            }
                            .padding(.vertical, 4)
                        } else {
                            ForEach(servers) { server in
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
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("root.server.\(server.displayName)")

                                    TermexIconButton(
                                        systemName: "pencil.circle",
                                        variant: .inline,
                                        action: {
                                            serverIDToEdit = server.id
                                        }
                                    )
                                    .accessibilityLabel("Edit \(server.displayName)")
                                    .accessibilityIdentifier("root.server.\(server.displayName).edit")
                                }
                                .contextMenu {
                                    Button {
                                        serverIDToEdit = server.id
                                    } label: {
                                        Label("Edit Server", systemImage: "pencil")
                                    }
                                    Button {
                                        SessionStore.shared.remove(serverID: server.id)
                                    } label: {
                                        Label("Disconnect Server", systemImage: "xmark.circle")
                                    }
                                    Button(role: .destructive) {
                                        deleteServer(server)
                                    } label: {
                                        Label("Delete Server", systemImage: "trash")
                                    }
                                }
                                .swipeActions(edge: .leading) {
                                    Button {
                                        serverIDToEdit = server.id
                                    } label: {
                                        Label("Edit", systemImage: "pencil")
                                    }
                                    .tint(.blue)
                                    Button {
                                        SessionStore.shared.remove(serverID: server.id)
                                    } label: {
                                        Label("Disconnect", systemImage: "xmark.circle")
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
                        NavigationLink("SSH Config") {
                            SSHConfigHostsView()
                        }
                        NavigationLink("Shared Servers") {
                            SharedServersView()
                        }
                        #if DEBUG
                            if UITestBootstrap.isEnabled {
                                Button("Demo Terminal") {
                                    showingDemoTerminal = true
                                }
                                .accessibilityIdentifier("root.demoTerminal")
                            }
                        #endif
                        NavigationLink("Snippets") {
                            SnippetsView()
                        }
                        NavigationLink("Keys") {
                            KeysView()
                        }
                        NavigationLink("Certificates") {
                            CertificatesView()
                        }
                        NavigationLink("Known Hosts") {
                            KnownHostsView()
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
                        NavigationLink("Settings") {
                            SettingsView()
                        }
                        .accessibilityIdentifier("root.settings")
                    }
                }
                .navigationTitle("Termex")
                .toolbar {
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
                                showingAddServer = true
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
            .sheet(isPresented: $showingDemoTerminal) {
                NavigationStack {
                    DemoTerminalView()
                }
            }
            .sheet(isPresented: $showingTransfersSheet) {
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
            consumeShortcutRequestIfNeeded()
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
            guard !didRestoreLastRoute, !servers.isEmpty, pendingAutoOpenServerID == nil else { return }
            restoreLastRoute()
            didRestoreLastRoute = true
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                appLock.applicationDidEnterBackground()
                sessionStore.applicationDidEnterBackground()
                TransferEngineRegistry.shared.livenessGuard.handleAppDidEnterBackground()
            case .active:
                appLock.applicationDidBecomeActive()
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
        .onChange(of: servers.map(\.id)) { _, _ in
            schedulePendingAutoOpen()
        }
        .onChange(of: NetworkMonitor.shared.isConnected) { previousConnection, isConnected in
            guard isConnected, !previousConnection, scenePhase == .active, !appLock.isLocked else { return }
            sessionStore.networkDidRestore(using: modelContext)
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
    }

    private func openServer(_ server: ServerProfile) {
        routeServerCache[server.id] = server
        RootRoutePersistence.save(.server(server.id))
        path.append(Route.server(server.id))
    }

    private var activeSessionCount: Int {
        servers.filter { sessionStore.isConnected(serverID: $0.id) }.count
    }

    private var runningTransferCount: Int {
        (transferRegistry.activeAcrossAllServers + TransferUITestFixtures.active)
            .filter { $0.state == .running }
            .count
    }

    private func scheduleLiveActivityUpdate() {
        let snapshot = TermexActivitySnapshot(
            activeSessions: activeSessionCount,
            runningTransfers: runningTransferCount,
            latestRenderHealth: nil
        )
        Task {
            await TermexLiveActivityController.shared.update(snapshot: snapshot)
        }
    }

    private var credentialIssueCount: Int {
        servers.filter { credentialIssueSummary(for: $0) != nil }.count
    }

    private func dashboardMetric(_ title: String, value: String, systemImage: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: systemImage)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
            Text(title)
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

        let server = ServerProfile(
            name: request.hostname,
            hostname: request.hostname,
            port: request.port ?? 22,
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
                ProgressView("Opening Server…")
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
                .font(.system(size: 28, weight: .semibold))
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
                    .font(.system(size: 42, weight: .semibold))
                Text("Termex Locked")
                    .font(.title2.weight(.semibold))
                Text("Unlock with \(appLock.biometryName) or your device passcode to return to your sessions.")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)

                if let error = appLock.lastErrorMessage {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                Button(appLock.isAuthenticating ? "Unlocking…" : "Unlock") {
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
