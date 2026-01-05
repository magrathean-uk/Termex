import SwiftUI
import UniformTypeIdentifiers
import Combine

@MainActor
final class SSHConfigHostsViewModel: ObservableObject {
    @Published var hosts: [ResolvedHostConfig] = []
    @Published var statusMessage: String?
    @Published var locationDescription: String = "Not set"
    @Published var isLoading = false
    @Published var presentingImporter = false

    func load() {
        isLoading = true
        locationDescription = SSHConfigStore.locationDescription()
        do {
            hosts = try SSHConfigStore.resolveHosts()
            statusMessage = nil
        } catch {
            hosts = []
            statusMessage = error.localizedDescription
        }
        isLoading = false
    }

    func importSelection(url: URL) {
        do {
            try SSHConfigStore.saveBookmark(for: url)
            load()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func clearSelection() {
        SSHConfigStore.clearBookmark()
        load()
    }
}

struct SSHConfigHostsView: View {
    @StateObject private var viewModel = SSHConfigHostsViewModel()

    var body: some View {
        ZStack {
            ColorTokens.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                    configSection
                    hostsSection
                }
                .padding(.horizontal, DesignTokens.spacing[3])
                .padding(.top, DesignTokens.spacing[4])
                .padding(.bottom, DesignTokens.spacing[5])
            }
        }
        .navigationTitle("SSH Config")
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $viewModel.presentingImporter,
            allowedContentTypes: [.folder, .plainText, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    viewModel.importSelection(url: url)
                }
            case .failure(let error):
                viewModel.statusMessage = error.localizedDescription
            }
        }
        .task {
            viewModel.load()
        }
    }

    private var configSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Config Source")
            InsetGroupedSection {
                VStack(spacing: 0) {
                    Button {
                        viewModel.presentingImporter = true
                    } label: {
                        SettingsRowLabel(
                            icon: "tray.and.arrow.down",
                            title: "Import Config Folder",
                            subtitle: viewModel.locationDescription,
                            trailingText: nil,
                            showsChevron: false
                        )
                        .padding(.vertical, DesignTokens.spacing[1])
                    }
                    .buttonStyle(.plain)

                    SettingsRowDivider()

                    Button {
                        viewModel.load()
                    } label: {
                        SettingsRowLabel(
                            icon: "arrow.clockwise",
                            title: "Refresh",
                            subtitle: nil,
                            trailingText: nil,
                            showsChevron: false
                        )
                        .padding(.vertical, DesignTokens.spacing[1])
                    }
                    .buttonStyle(.plain)

                    SettingsRowDivider()

                    Button {
                        viewModel.clearSelection()
                    } label: {
                        SettingsRowLabel(
                            icon: "xmark.circle",
                            title: "Clear Selection",
                            subtitle: nil,
                            trailingText: nil,
                            showsChevron: false
                        )
                        .padding(.vertical, DesignTokens.spacing[1])
                    }
                    .buttonStyle(.plain)
                }
            }

            if let statusMessage = viewModel.statusMessage {
                SurfaceCard {
                    Text(statusMessage)
                        .font(.caption)
                        .foregroundStyle(ColorTokens.textSecondary)
                }
            }
        }
    }

    private var hostsSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Resolved Hosts")

            if viewModel.hosts.isEmpty {
                SurfaceCard {
                    Text(viewModel.isLoading ? "Loading..." : "No hosts resolved.")
                        .font(.caption)
                        .foregroundStyle(ColorTokens.textSecondary)
                }
            } else {
                InsetGroupedSection {
                    VStack(spacing: 0) {
                        ForEach(Array(viewModel.hosts.enumerated()), id: \.element.id) { index, host in
                            NavigationLink {
                                ResolvedHostDetailView(config: host)
                            } label: {
                                HStack(spacing: DesignTokens.spacing[2]) {
                                    Image(systemName: "terminal")
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(ColorTokens.accent)
                                        .frame(width: 24, alignment: .leading)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(host.hostAlias)
                                            .font(.bodySemibold)
                                            .foregroundStyle(ColorTokens.textPrimary)
                                        Text("\(host.user ?? "")@\(host.hostName):\(host.port ?? 22)")
                                            .font(.caption)
                                            .foregroundStyle(ColorTokens.textSecondary)
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.right")
                                        .font(.captionSemibold)
                                        .foregroundStyle(ColorTokens.textSecondary)
                                }
                                .padding(.vertical, AppSpacing.m)
                                .padding(.horizontal, AppSpacing.m)
                            }
                            .buttonStyle(.plain)

                            if index < viewModel.hosts.count - 1 {
                                SettingsRowDivider()
                            }
                        }
                    }
                }
            }
        }
    }
}

struct ResolvedHostDetailView: View {
    let config: ResolvedHostConfig

    var body: some View {
        ZStack {
            ColorTokens.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                    connectionSection
                    authSection
                    forwardingSection
                    algorithmsSection
                }
                .padding(.horizontal, DesignTokens.spacing[3])
                .padding(.top, DesignTokens.spacing[4])
                .padding(.bottom, DesignTokens.spacing[5])
            }
        }
        .navigationTitle(config.hostAlias)
        .navigationBarTitleDisplayMode(.inline)
    }

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Connection")
            InsetGroupedSection {
                VStack(spacing: 0) {
                    detailRow(title: "HostName", value: config.hostName)
                    SettingsRowDivider()
                    detailRow(title: "User", value: config.user ?? "")
                    SettingsRowDivider()
                    detailRow(title: "Port", value: "\(config.port ?? 22)")
                    SettingsRowDivider()
                    detailRow(title: "ProxyJump", value: formatList(config.proxyJump))
                    SettingsRowDivider()
                    detailRow(title: "ServerAliveInterval", value: formatOptionalInt(config.serverAliveInterval))
                    SettingsRowDivider()
                    detailRow(title: "ServerAliveCountMax", value: formatOptionalInt(config.serverAliveCountMax))
                }
            }
        }
    }

    private var authSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Auth")
            InsetGroupedSection {
                VStack(spacing: 0) {
                    detailRow(title: "IdentityFile", value: formatList(config.identityFiles))
                    SettingsRowDivider()
                    detailRow(title: "IdentitiesOnly", value: formatOptionalBool(config.identitiesOnly))
                    SettingsRowDivider()
                    detailRow(title: "ForwardAgent", value: formatOptionalBool(config.forwardAgent))
                }
            }
        }
    }

    private var forwardingSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Forwarding")
            InsetGroupedSection {
                VStack(spacing: 0) {
                    detailRow(title: "LocalForward", value: formatForwardList(config.localForwards))
                    SettingsRowDivider()
                    detailRow(title: "RemoteForward", value: formatForwardList(config.remoteForwards))
                    SettingsRowDivider()
                    detailRow(title: "DynamicForward", value: formatForwardList(config.dynamicForwards))
                }
            }
        }
    }

    private var algorithmsSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Algorithms")
            InsetGroupedSection {
                VStack(spacing: 0) {
                    detailRow(title: "HostKeyAlgorithms", value: formatList(config.hostKeyAlgorithms))
                    SettingsRowDivider()
                    detailRow(title: "PubkeyAcceptedAlgorithms", value: formatList(config.pubkeyAcceptedAlgorithms))
                }
            }
        }
    }

    private func detailRow(title: String, value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DesignTokens.spacing[2]) {
            Text(title)
                .font(.captionSemibold)
                .foregroundStyle(ColorTokens.textSecondary)
                .frame(width: 160, alignment: .leading)

            Text(value.isEmpty ? "-" : value)
                .font(.caption)
                .foregroundStyle(ColorTokens.textPrimary)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 0)
        }
        .padding(.vertical, DesignTokens.spacing[1])
        .padding(.horizontal, AppSpacing.m)
    }

    private func formatList(_ values: [String]) -> String {
        values.isEmpty ? "-" : values.joined(separator: ", ")
    }

    private func formatOptionalInt(_ value: Int?) -> String {
        value.map(String.init) ?? "-"
    }

    private func formatOptionalBool(_ value: Bool?) -> String {
        guard let value else { return "-" }
        return value ? "yes" : "no"
    }

    private func formatForwardList(_ values: [SSHForwardSpec]) -> String {
        guard !values.isEmpty else { return "-" }
        return values.map { forward in
            if let targetHost = forward.targetHost, let targetPort = forward.targetPort {
                return "\(forward.bindAddress):\(forward.bindPort) -> \(targetHost):\(targetPort)"
            }
            return "\(forward.bindAddress):\(forward.bindPort)"
        }.joined(separator: "; ")
    }
}
