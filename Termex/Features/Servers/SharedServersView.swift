import SwiftData
import SwiftUI

struct SharedServersView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var discovery = SharedServerDiscovery()
    @State private var seedToSave: ServerDraftSeed?
    @Query(sort: \ServerProfile.name) private var savedServers: [ServerProfile]

    var body: some View {
        List {
            Section {
                discoverySummaryRow
            }

            Section("Nearby") {
                stateContent
            }
        }
        .refreshable {
            discovery.refresh()
        }
        .navigationTitle("Shared Servers")
        .screenTitleStyle()
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh", systemImage: "arrow.clockwise") {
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
        .sheet(item: $seedToSave) { seed in
            EditServerView(server: nil, seed: seed)
        }
    }

    private var listState: ImportListState {
        switch discovery.state {
        case .idle, .searching:
            return .loading
        case .empty:
            return .empty(message: "No shared servers found. Bonjour only shows SSH services announced on your current local network.")
        case let .offline(message):
            return .unavailable(
                title: "Discovery Offline",
                message: message.isEmpty ? "The network browser is offline or waiting for Local Network permission." : message,
                recovery: .openSettings
            )
        case let .failed(message):
            return .unavailable(
                title: "Discovery Failed",
                message: message.isEmpty ? "Bonjour discovery could not start." : message,
                recovery: .retry
            )
        case .ready:
            return discovery.services.isEmpty
                ? .empty(message: "No shared servers found. Bonjour only shows SSH services announced on your current local network.")
                : .loaded
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        if listState == .loaded {
            ForEach(discovery.services) { service in
                serviceRow(service)
            }
        } else {
            ImportListStatusRow(state: listState, loadingTitle: "Searching for shared servers") { recovery in
                switch recovery {
                case .openSettings: ImportListStatusRow.openSettings()
                default: discovery.refresh()
                }
            }
        }
    }

    private var discoverySummaryRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TermexDesign.Brand.accent)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                Text("Nearby SSH Discovery")
                    .font(TermexDesign.Typography.rowTitle)
                Text(heroSubtitle)
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Text("\(discovery.services.count)")
                .font(TermexDesign.Typography.rowTitle.monospacedDigit())
                .monospacedDigit()
        }
        .padding(.vertical, 4)
    }

    private var heroSubtitle: String {
        switch discovery.state {
        case .idle, .searching:
            return "Searching the local network for SSH services."
        case .empty:
            return "No shared servers found yet."
        case .offline:
            return "Network discovery is offline."
        case .failed:
            return "Discovery failed to start."
        case .ready:
            return discovery.services.contains(where: \.canSave)
                ? "Resolved servers are ready to save into Termex."
                : discovery.services.allSatisfy(\.lookupFailed)
                    ? "No address was found for the servers below."
                    : "Found servers are still resolving."
        }
    }

    private func savedServer(for service: DiscoveredSSHService) -> ServerProfile? {
        guard let host = service.hostName, let port = service.port else { return nil }
        // Bonjour does not announce a user, so any saved user at this host and port matches.
        return SavedServerMatcher.savedServer(host: host, port: port, user: nil, in: savedServers)
    }

    private func serviceRow(_ service: DiscoveredSSHService) -> some View {
        let saved = savedServer(for: service)
        return HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(TermexDesign.Brand.accent)
                .frame(width: 24)

            VStack(alignment: .leading, spacing: 4) {
                // Source label (Bonjour service name) and resolved destination stay distinct.
                TermexRowLabel(service.serviceName, subtitle: "Bonjour · \(service.endpointDescription)")
                if let saved {
                    SavedBadge(savedName: saved.displayName)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if saved != nil {
                EmptyView()
            } else if service.canSave {
                Button("Save") {
                    seedToSave = service.serverSeed
                }
                .font(TermexDesign.Typography.chromeTitle)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("sharedServers.save.\(service.serviceName)")
            } else if service.lookupFailed {
                Button("Retry") {
                    discovery.retryLookup(for: service.id)
                }
                .font(TermexDesign.Typography.chromeTitle)
                .buttonStyle(.borderless)
                .accessibilityLabel("Retry \(service.serviceName)")
                .accessibilityIdentifier("sharedServers.retry.\(service.serviceName)")
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Resolving host details")
            }
        }
        .padding(.vertical, 4)
    }
}
