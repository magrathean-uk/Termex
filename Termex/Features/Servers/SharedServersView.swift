import SwiftData
import SwiftUI

struct SharedServersView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var modelContext
    @State private var discovery = SharedServerDiscovery()
    @State private var seedToSave: ServerDraftSeed?

    var body: some View {
        VStack(spacing: 0) {
            sharedServersHeader

            List {
                Section {
                    discoverySummaryRow
                }

                Section("Nearby") {
                    stateContent
                }
            }
            .listStyle(.plain)
            .refreshable {
                discovery.refresh()
            }
        }
        .navigationBarBackButtonHidden(true)
        .toolbarVisibility(.hidden, for: .navigationBar)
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

    private var sharedServersHeader: some View {
        HStack(spacing: 10) {
            headerIcon("chevron.left", label: "Back") {
                dismiss()
            }
            .accessibilityIdentifier("BackButton")

            Text("Shared Servers")
                .font(TermexDesign.Typography.display)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .center)

            headerIcon("arrow.clockwise", label: "Refresh") {
                discovery.refresh()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(Color(.separator).opacity(0.25))
                .frame(height: 1)
        }
    }

    private func headerIcon(_ systemName: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: TermexDesign.Icon.toolbar, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var stateContent: some View {
        switch discovery.state {
        case .idle, .searching:
            loadingState
        case .empty:
            emptyState
        case let .offline(message):
            messageState(
                title: "Discovery Offline",
                systemImage: "wifi.slash",
                message: message.isEmpty ? "The network browser is offline or waiting for permission." : message
            )
        case let .failed(message):
            messageState(
                title: "Discovery Failed",
                systemImage: "exclamationmark.triangle",
                message: message.isEmpty ? "Bonjour discovery could not start." : message
            )
        case .ready:
            if discovery.services.isEmpty {
                emptyState
            } else {
                ForEach(discovery.services) { service in
                    serviceRow(service)
                }
            }
        }
    }

    private var discoverySummaryRow: some View {
        HStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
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
                : "Found servers are still resolving."
        }
    }

    private var loadingState: some View {
        HStack(spacing: 12) {
            ProgressView()
                .controlSize(.small)
            TermexRowLabel(
                "Searching for shared servers",
                subtitle: "Bonjour discovery is scanning the local network now."
            )
        }
        .padding(.vertical, 4)
    }

    private var emptyState: some View {
        messageState(
            title: "No Shared Servers Yet",
            systemImage: "dot.radiowaves.left.and.right",
            message: "Bonjour discovery only shows SSH services announced on your current local network."
        )
    }

    private func messageState(title: String, systemImage: String, message: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage)
                .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 24)
            TermexRowLabel(title, subtitle: message)
        }
        .padding(.vertical, 4)
    }

    private func serviceRow(_ service: DiscoveredSSHService) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "server.rack")
                .font(.system(size: TermexDesign.Icon.inline, weight: .semibold))
                .foregroundStyle(TermexDesign.Brand.accent)
                .frame(width: 24)

            TermexRowLabel(service.serviceName, subtitle: service.endpointDescription)
                .frame(maxWidth: .infinity, alignment: .leading)

            if service.canSave {
                Button("Save") {
                    // The writer enforces the free limit; this avoids a form that would be refused.
                    if ServerProfileWriter.hasRoom(context: modelContext) {
                        seedToSave = service.serverSeed
                    } else {
                        PaywallPresenter.shared.requestUpgrade(for: .unlimitedServers)
                    }
                }
                .font(TermexDesign.Typography.chromeTitle)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("sharedServers.save.\(service.serviceName)")
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Resolving host details")
            }
        }
        .padding(.vertical, 4)
    }
}
