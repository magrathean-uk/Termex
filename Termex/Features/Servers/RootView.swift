import SwiftData
import SwiftUI

struct RootView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(SubscriptionManager.self) private var subscriptionManager

    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    @Query(sort: \Workplace.name) private var workplaces: [Workplace]
    @State private var showingAddServer = false
    @State private var showingAddWorkplace = false
    @State private var serverToEdit: ServerProfile?
    @State private var workplaceToEdit: Workplace?

    var body: some View {
        NavigationStack {
            List {
                if subscriptionManager.isDemoMode {
                    Section {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Demo Mode Enabled", systemImage: "sparkles")
                                .font(.headline)
                            Text("Explore Termex with sample data. Live SSH sessions are disabled.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            NavigationLink("Open Demo Terminal") {
                                DemoTerminalView()
                            }
                        }
                        .padding(.vertical, 4)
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
                                TerminalWorkspaceView(initialServers: getServers(for: workplace))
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
                                if subscriptionManager.isDemoMode,
                                   server.hostname == "demo.termex.app"
                                {
                                    DemoTerminalView()
                                } else {
                                    TerminalScreen(server: server)
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(server.displayName)
                                        .font(.headline)
                                    Text("\(server.username)@\(server.hostname):\(server.port)")
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions(edge: .leading) {
                                Button {
                                    serverToEdit = server
                                } label: {
                                    Label("Edit", systemImage: "pencil")
                                }
                                .tint(.blue)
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
        }
        .background(KnownHostsPromptPresenter(coordinator: .shared))
    }

    private func deleteServer(_ server: ServerProfile) {
        if let id = server.passwordKeychainID {
            LocalSecureStore.delete(id: id)
        }
        modelContext.delete(server)
        try? modelContext.save()
    }

    private func deleteWorkplace(_ workplace: Workplace) {
        modelContext.delete(workplace)
        try? modelContext.save()
    }

    private func getServers(for workplace: Workplace) -> [ServerProfile] {
        let ids = Set(workplace.serverIDs)
        return servers.filter { ids.contains($0.id) }
    }
}
