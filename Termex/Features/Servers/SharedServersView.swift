import SwiftUI

struct SharedServersView: View {
    @State private var discovery = SharedServerDiscovery()
    @State private var seedToSave: ServerDraftSeed?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                heroCard
                stateContent
            }
            .padding(18)
        }
        .background(Color(.systemGroupedBackground))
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
        .sheet(item: $seedToSave) { seed in
            EditServerView(server: nil, seed: seed)
        }
    }

    @ViewBuilder
    private var stateContent: some View {
        switch discovery.state {
        case .idle, .searching:
            loadingState
        case .empty:
            emptyState
        case .offline(let message):
            failureState(
                title: "Discovery Offline",
                message: message.isEmpty ? "The network browser is offline or waiting for permission." : message
            )
        case .failed(let message):
            failureState(
                title: "Discovery Failed",
                message: message.isEmpty ? "Bonjour discovery could not start." : message
            )
        case .ready:
            if discovery.services.isEmpty {
                emptyState
            } else {
                LazyVStack(spacing: 12) {
                    ForEach(discovery.services) { service in
                        serviceCard(service)
                    }
                }
            }
        }
    }

    private var heroCard: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: 18, weight: .semibold))
                .frame(width: 40, height: 40)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text("Nearby SSH Discovery")
                    .font(.headline)
                Text(heroSubtitle)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Text("\(discovery.services.count)")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(.separator).opacity(0.18), lineWidth: 1)
        )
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
                : "Found servers are still resolving."
        }
    }

    private var loadingState: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Searching for shared servers")
                .font(.headline)
            Text("Bonjour discovery is scanning the local network now.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(.separator).opacity(0.18), lineWidth: 1)
        )
        .padding(.top, 24)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "No Shared Servers Yet",
            systemImage: "dot.radiowaves.left.and.right",
            description: Text("Bonjour discovery only shows SSH services announced on your current local network.")
        )
        .frame(maxWidth: .infinity)
        .padding(.top, 36)
    }

    private func failureState(title: String, message: String) -> some View {
        ContentUnavailableView(
            title,
            systemImage: "exclamationmark.triangle.fill",
            description: Text(message)
        )
        .frame(maxWidth: .infinity)
        .padding(.top, 36)
    }

    private func serviceCard(_ service: DiscoveredSSHService) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "server.rack")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(width: 34, height: 34)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                VStack(alignment: .leading, spacing: 3) {
                    Text(service.serviceName)
                        .font(.headline)
                    Text(service.endpointDescription)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }

            if service.canSave {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Text("Resolved and ready to save.")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                Button {
                    seedToSave = service.serverSeed
                } label: {
                    Label("Save as Server", systemImage: "plus.circle.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Resolving host details.")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(.separator).opacity(0.18), lineWidth: 1)
        )
    }
}
