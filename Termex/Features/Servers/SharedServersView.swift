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
        case let .offline(message):
            failureState(
                title: "Discovery Offline",
                message: message.isEmpty ? "The network browser is offline or waiting for permission." : message
            )
        case let .failed(message):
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
                .font(.system(size: TermexDesign.Icon.feature, weight: .semibold))
                .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text("Nearby SSH Discovery")
                    .font(TermexDesign.Typography.rowTitle)
                Text(heroSubtitle)
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 12)

            Text("\(discovery.services.count)")
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .padding(18)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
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
                .font(TermexDesign.Typography.rowTitle)
            Text("Bonjour discovery is scanning the local network now.")
                .font(TermexDesign.Typography.helper)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .padding(28)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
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
                    .font(.system(size: TermexDesign.Icon.chrome, weight: .semibold))
                    .frame(width: TermexDesign.Control.compactPillMinHeight, height: TermexDesign.Control.compactPillMinHeight)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous))

                TermexRowLabel(service.serviceName, subtitle: service.endpointDescription)

                Spacer(minLength: 0)
            }

            if service.canSave {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                        .foregroundStyle(.green)
                    Text("Resolved and ready to save.")
                        .font(TermexDesign.Typography.helper.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                }

                Button {
                    seedToSave = service.serverSeed
                } label: {
                    Label("Save as Server", systemImage: "plus.circle.fill")
                        .font(TermexDesign.Typography.chromeTitle)
                        .frame(maxWidth: .infinity)
                        .frame(minHeight: TermexDesign.Control.compactPillMinHeight)
                }
                .buttonStyle(.borderedProminent)
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Resolving host details.")
                        .font(TermexDesign.Typography.helper.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: TermexDesign.Radius.card, style: .continuous)
                .stroke(Color(.separator).opacity(0.18), lineWidth: 1)
        )
    }
}
