import SwiftUI
import UIKit

/// Loading, unavailable and empty rows shared by the SSH Config, Shared Servers and Tailnet lists.
/// A loading list always shows a spinner, so it never reads as a finished empty search.
struct ImportListStatusRow: View {
    let state: ImportListState
    var loadingTitle: String = "Loading"
    var recover: (ImportListState.Recovery) -> Void = { _ in }

    var body: some View {
        switch state {
        case .loading:
            HStack(spacing: 12) {
                ProgressView()
                Text(loadingTitle)
                    .foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        case let .unavailable(title, message, recovery):
            VStack(alignment: .leading, spacing: 8) {
                Label(title, systemImage: "exclamationmark.triangle")
                    .font(TermexDesign.Typography.rowTitle)
                Text(message)
                    .font(TermexDesign.Typography.rowSubtitle)
                    .foregroundStyle(.secondary)
                Button(Self.title(for: recovery)) {
                    recover(recovery)
                }
            }
        case let .empty(message):
            Text(message)
                .foregroundStyle(.secondary)
        case .loaded:
            EmptyView()
        }
    }

    static func title(for recovery: ImportListState.Recovery) -> String {
        switch recovery {
        case .retry: return "Retry"
        case .openSettings: return "Open Settings"
        case .signIn: return "Sign In"
        case .chooseFile: return "Choose Config"
        }
    }

    static func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }
}

/// Marks a discovered entry that already matches a saved profile.
struct SavedBadge: View {
    let savedName: String?

    var body: some View {
        Label(savedName.map { "Already saved as \($0)" } ?? "Already saved", systemImage: "checkmark.circle.fill")
            .font(TermexDesign.Typography.caption)
            .foregroundStyle(.secondary)
    }
}

/// Imported, skipped and failed counts with a reason for each entry that was not imported.
struct ImportOutcomeSummary: View {
    let outcome: ImportOutcome

    var body: some View {
        Section("Import Result") {
            Text(outcome.summary)
            ForEach(outcome.skipped) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Skipped: \(entry.label)")
                    Text(entry.reason)
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(outcome.failed) { entry in
                VStack(alignment: .leading, spacing: 2) {
                    Text("Failed: \(entry.label)")
                    Text(entry.reason)
                        .font(TermexDesign.Typography.caption)
                        .foregroundStyle(.red)
                }
            }
            if outcome.hasProblems {
                Text("Skipped and failed entries stay selected so you can retry.")
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }
}
