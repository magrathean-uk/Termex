import SwiftUI

struct SharedServersView: View {
    @State private var discovery = SharedServerDiscovery()
    @State private var seedToSave: ServerDraftSeed?

    var body: some View {
        List {
            Section("Shared Servers") {
                if discovery.services.isEmpty {
                    Text("No SSH services discovered on this network yet.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(discovery.services) { service in
                        VStack(alignment: .leading, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(service.serviceName)
                                    .font(.headline)
                                Text(service.endpointDescription)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }

                            if let seed = service.serverSeed {
                                Button {
                                    seedToSave = seed
                                } label: {
                                    Label("Save as Server", systemImage: "plus.circle")
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            Section {
                Text("Bonjour discovery only shows SSH services announced on your current local network.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Shared Servers")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh") {
                    discovery.refresh()
                }
            }
        }
        .onAppear {
            discovery.start()
        }
        .onDisappear {
            discovery.stop()
        }
        .alert(
            "Discovery Error",
            isPresented: Binding(
                get: { discovery.errorMessage != nil },
                set: { if !$0 { discovery.errorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(discovery.errorMessage ?? "Unknown error")
        }
        .sheet(item: $seedToSave) { seed in
            EditServerView(server: nil, seed: seed)
        }
    }
}
