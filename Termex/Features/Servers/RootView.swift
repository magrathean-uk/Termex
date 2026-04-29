import SwiftData
import SwiftUI
import os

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

                    let activeSessions = servers.filter { sessionStore.isConnected(serverID: $0.id) }
                    if !activeSessions.isEmpty {
                        Section("Active Sessions") {
                            ForEach(activeSessions) { server in
                                NavigationLink {
                                    TerminalScreen(server: server)
                                } label: {
                                    HStack(spacing: 10) {
                                        Circle()
                                            .fill(Color.green)
                                            .frame(width: 8, height: 8)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(server.displayName)
                                                .font(.headline)
                                            Text("\(server.username)@\(server.hostname):\(server.port)")
                                                .font(.subheadline)
                                                .foregroundStyle(.secondary)
                                            if let summary = credentialIssueSummary(for: server) {
                                                Text(summary)
                                                    .font(.caption2)
                                                    .foregroundStyle(.orange)
                                            }
                                        }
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
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(workplace.name)
                                            .font(.headline)
                                        Text("\(workplace.serverIDs.count) servers")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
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
                            Text("Add a server to start a session.")
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(servers) { server in
                                HStack(spacing: 10) {
                                    Button {
                                        openServer(server)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Circle()
                                                .fill(sessionStore.isConnected(serverID: server.id) ? Color.green : Color.clear)
                                                .frame(width: 8, height: 8)
                                            VStack(alignment: .leading, spacing: 4) {
                                                Text(server.displayName)
                                                    .font(.headline)
                                                Text("\(server.username)@\(server.hostname):\(server.port)")
                                                    .font(.subheadline)
                                                    .foregroundStyle(.secondary)
                                                if let summary = credentialIssueSummary(for: server) {
                                                    Text(summary)
                                                        .font(.caption2)
                                                        .foregroundStyle(.orange)
                                                }
                                            }
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityIdentifier("root.server.\(server.displayName)")

                                    Button {
                                        serverIDToEdit = server.id
                                    } label: {
                                        Image(systemName: "pencil.circle")
                                            .font(.title3)
                                            .foregroundStyle(.secondary)
                                            .frame(width: 44, height: 44)
                                            .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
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
                    case .server(let serverID):
                        ServerRouteView(
                            serverID: serverID,
                            initialServer: routeServerCache[serverID]
                        ) {
                            closeNavigationPath()
                        }
                    case .workplace(let workplaceID):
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
                    case .workspace(let ids):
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
                   let server = resolvedServer(for: serverID) {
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
            if appLock.isEnabled, scenePhase != .active {
                PrivacyShieldOverlay()
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
            if appLock.isLocked {
                AppLockOverlay()
                    .transition(.opacity)
            }
        }
        .onAppear {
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
    }

    private func openServer(_ server: ServerProfile) {
        routeServerCache[server.id] = server
        RootRoutePersistence.save(.server(server.id))
        path.append(Route.server(server.id))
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
            for attempt in 0..<20 {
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
                  servers.contains(where: { $0.id == serverID }) else {
                RootRoutePersistence.clear()
                restoreResumableSessionsIfNeeded(target: resumeTarget)
                return
            }
            path.append(Route.server(serverID))
        case .workplace:
            guard let workplaceID = persistedRoute.id,
                  workplaces.contains(where: { $0.id == workplaceID }) else {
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

        for attempt in 0..<20 {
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
