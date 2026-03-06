import SwiftData
import SwiftUI
import os

struct RootView: View {
    private enum Route: Hashable {
        case server(UUID)
    }

    @Environment(\.modelContext) private var modelContext
    @Environment(\.scenePhase) private var scenePhase
    @Environment(SubscriptionManager.self) private var subscriptionManager

    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    @Query(sort: \Workplace.name) private var workplaces: [Workplace]
    @ObservedObject private var sessionStore: SessionStore = .shared
    @State private var showingAddServer = false
    @State private var showingAddWorkplace = false
    @State private var serverToEdit: ServerProfile?
    @State private var workplaceToEdit: Workplace?
    @State private var path = NavigationPath()
    @State private var didAutoOpenOnboardingServer = false

    private let autoOpenServerID: UUID?
    private let onAutoOpenConsumed: (() -> Void)?

    init(
        autoOpenServerID: UUID? = nil,
        onAutoOpenConsumed: (() -> Void)? = nil
    ) {
        self.autoOpenServerID = autoOpenServerID
        self.onAutoOpenConsumed = onAutoOpenConsumed
    }

    var body: some View {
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

                let restorableSessions = servers.filter {
                    sessionStore.hasRetainedSession(serverID: $0.id) && !sessionStore.isConnected(serverID: $0.id)
                }
                if !restorableSessions.isEmpty {
                    Section("Restorable Sessions") {
                        ForEach(restorableSessions) { server in
                            NavigationLink {
                                TerminalScreen(server: server)
                            } label: {
                                HStack(spacing: 10) {
                                    Circle()
                                        .fill(Color.orange)
                                        .frame(width: 8, height: 8)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(server.displayName)
                                            .font(.headline)
                                        Text("Will reconnect when opened")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) {
                                    SessionStore.shared.remove(serverID: server.id)
                                } label: {
                                    Label("Remove", systemImage: "xmark.circle")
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
                            NavigationLink {
                                TerminalScreen(server: server)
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
                                    }
                                }
                            }
                            .swipeActions(edge: .leading) {
                                Button {
                                    serverToEdit = server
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

                Section {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Label("Settings", systemImage: "gear")
                    }
                }
            }
            .navigationTitle("Termex")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            showingAddServer = true
                        } label: {
                            Label("Add Server", systemImage: "server.rack")
                        }
                        Button {
                            showingAddWorkplace = true
                        } label: {
                            Label("Add Workplace", systemImage: "folder")
                        }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingAddServer) {
                EditServerView(server: nil)
            }
            .sheet(isPresented: $showingAddWorkplace) {
                EditWorkplaceView(workplace: nil)
            }
            .sheet(item: $serverToEdit) { server in
                EditServerView(server: server)
            }
            .sheet(item: $workplaceToEdit) { workplace in
                EditWorkplaceView(workplace: workplace)
            }
            .navigationDestination(for: Route.self) { route in
                switch route {
                case .server(let serverID):
                    if let server = servers.first(where: { $0.id == serverID }) {
                        TerminalScreen(server: server)
                    } else {
                        ContentUnavailableView(
                            "Server Not Found",
                            systemImage: "exclamationmark.triangle",
                            description: Text("The onboarding server could not be loaded.")
                        )
                    }
                }
            }
        }
        .onAppear {
            sessionStore.restorePersistedSessions(from: servers, using: modelContext)
            guard !didAutoOpenOnboardingServer,
                let serverID = autoOpenServerID
            else { return }

            didAutoOpenOnboardingServer = true
            path.append(Route.server(serverID))
            onAutoOpenConsumed?()
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                sessionStore.applicationDidEnterBackground()
            case .active:
                sessionStore.applicationDidBecomeActive(using: modelContext)
            case .inactive:
                break
            @unknown default:
                break
            }
        }
        .background(KnownHostsPromptPresenter(coordinator: .shared))
    }

    private func deleteServer(_ server: ServerProfile) {
        SessionStore.shared.remove(serverID: server.id)
        if let id = server.passwordKeychainID {
            LocalSecureStore.delete(id: id)
        }
        modelContext.delete(server)
        do {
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

    private func getServers(for workplace: Workplace) -> [ServerProfile] {
        let ids = Set(workplace.serverIDs)
        return servers.filter { ids.contains($0.id) }
    }
}
