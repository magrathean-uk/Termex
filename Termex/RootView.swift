import SwiftUI
import SwiftData

struct RootView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    @State private var showingAdd = false
    @State private var serverToEdit: ServerProfile?

    var body: some View {
        NavigationStack {
            List {
                Section("Workspace") {
                    NavigationLink("Multi-Terminal") {
                        TerminalWorkspaceView()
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
                    Button {
                        showingAdd = true
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingAdd) {
                EditServerView(server: nil)
            }
            .sheet(item: $serverToEdit) { server in
                EditServerView(server: server)
            }
        }
        .background(KnownHostsPromptPresenter(coordinator: .shared))
    }

    private func deleteServer(_ server: ServerProfile) {
        if let id = server.passwordKeychainID {
            KeychainHelper.delete(id: id)
        }
        modelContext.delete(server)
        try? modelContext.save()
    }
}
