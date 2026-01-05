import Foundation
import SwiftUI
import SwiftData

struct KnownHostsView: View {
    @Environment(\.modelContext) private var modelContext
    @Query(sort: [SortDescriptor(\KnownHostRecord.hostname), SortDescriptor(\KnownHostRecord.port)])
    private var knownHosts: [KnownHostRecord]

    var body: some View {
        ZStack {
            ColorTokens.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.spacing[4]) {
                    section
                }
                .padding(.horizontal, DesignTokens.spacing[3])
                .padding(.top, DesignTokens.spacing[4])
                .padding(.bottom, DesignTokens.spacing[5])
            }
        }
        .navigationTitle("Known Hosts")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var section: some View {
        VStack(alignment: .leading, spacing: DesignTokens.spacing[2]) {
            SectionHeader(title: "Trusted Keys")
            if knownHosts.isEmpty {
                SurfaceCard {
                    Text("No known hosts yet.")
                        .font(.footnote)
                        .foregroundStyle(ColorTokens.textSecondary)
                }
            } else {
                InsetGroupedSection {
                    VStack(spacing: 0) {
                        ForEach(Array(knownHosts.enumerated()), id: \.element.id) { index, host in
                            KnownHostRow(host: host, onDelete: { delete(host) })
                                .padding(.vertical, DesignTokens.spacing[1])

                            if index < knownHosts.count - 1 {
                                SettingsRowDivider()
                            }
                        }
                    }
                }
            }
        }
    }

    private func delete(_ host: KnownHostRecord) {
        modelContext.delete(host)
        try? modelContext.save()
    }
}

private struct KnownHostRow: View {
    let host: KnownHostRecord
    let onDelete: () -> Void

    var body: some View {
        HStack(spacing: DesignTokens.spacing[2]) {
            Image(systemName: "lock.shield")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(ColorTokens.accent)
                .frame(width: 24, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                Text("\(host.hostname):\(host.port)")
                    .font(.bodySemibold)
                    .foregroundStyle(ColorTokens.textPrimary)
                Text("\(host.keyType) • \(host.keyFingerprint)")
                    .font(.footnote)
                    .foregroundStyle(ColorTokens.textSecondary)
                Text("Added \(host.createdAt.formatted(date: .numeric, time: .omitted))")
                    .font(.caption)
                    .foregroundStyle(ColorTokens.textSecondary)
            }

            Spacer()

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .font(.captionSemibold)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Remove known host")
        }
    }
}
