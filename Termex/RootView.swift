import SwiftUI
import SwiftData

struct RootView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: \ServerProfile.name) private var servers: [ServerProfile]
    @State private var showingAdd = false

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
                        }
                        .onDelete(perform: deleteServers)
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
        }
        .background(KnownHostsPromptPresenter(coordinator: .shared))
    }

    private func deleteServers(at offsets: IndexSet) {
        for index in offsets {
            let server = servers[index]
            if let id = server.passwordKeychainID {
                KeychainHelper.delete(id: id)
            }
            modelContext.delete(server)
        }
        try? modelContext.save()
    }
}
