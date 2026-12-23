import ConfigKit
import SwiftUI

/// The hosts of the imported SSH config, to fill in a server form with one of them.
struct SSHConfigHostPicker: View {
    let hosts: [ResolvedHostConfig]
    let onSelect: (ResolvedHostConfig) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var matchingHosts: [ResolvedHostConfig] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return hosts }
        return hosts.filter {
            $0.hostAlias.localizedCaseInsensitiveContains(query)
                || $0.hostName.localizedCaseInsensitiveContains(query)
        }
    }

    var body: some View {
        List(matchingHosts) { host in
            Button {
                onSelect(host)
                dismiss()
            } label: {
                TermexRowLabel(
                    host.hostAlias,
                    subtitle: "\(host.user ?? "?")@\(host.hostName):\(host.port ?? 22)"
                )
            }
            .foregroundStyle(.primary)
        }
        .overlay {
            if matchingHosts.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
        .searchable(text: $searchText, prompt: "Search hosts")
        .navigationTitle("SSH Config")
        .navigationBarTitleDisplayMode(.inline)
    }
}
