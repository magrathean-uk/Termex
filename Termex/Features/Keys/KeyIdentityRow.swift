import SwiftUI
import UIKit

/// Text rules for key identity rows. Kept separate from the views so the
/// wording is checked without rendering.
enum KeyIdentityPresentation {
    /// `encrypted` is nil when the private key cannot be read, in which case
    /// the passphrase status is not claimed either way.
    static func passphraseStatus(encrypted: Bool?, passphraseSaved: Bool, savedPassphraseMissing: Bool) -> String {
        if passphraseSaved {
            return savedPassphraseMissing ? "Passphrase not saved" : "Passphrase saved"
        }
        switch encrypted {
        case .some(true): return "Passphrase not saved"
        case .some(false): return "No passphrase"
        case .none: return "Passphrase status unknown"
        }
    }

    static func certificateSummary(count: Int) -> String? {
        count > 0 ? "\(TermexDesign.plural(count, "certificate")) attached" : nil
    }

    /// Full `SHA256:` form of a fingerprint, whether or not it carries the prefix.
    static func fullFingerprint(_ fingerprint: String?) -> String? {
        guard let fingerprint, !fingerprint.isEmpty else { return nil }
        return fingerprint.hasPrefix("SHA256:") ? fingerprint : "SHA256:\(fingerprint)"
    }

    static func abbreviated(_ full: String) -> String {
        guard full.count > 26 else { return full }
        return "\(full.prefix(17))…\(full.suffix(6))"
    }
}

/// Identity first: name, type, fingerprint (shortened; tap for all of it and
/// long-press to copy), then plain-text status lines.
struct KeyIdentityRow: View {
    let name: String
    let keyType: String
    let fingerprint: String?
    let statusLines: [String]
    var warningLines: [String] = []

    @State private var showsFullFingerprint = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name)
                .font(TermexDesign.Typography.rowTitle)
                .lineLimit(2)
                .truncationMode(.middle)
            Text(keyType)
                .font(TermexDesign.Typography.metadata)
                .foregroundStyle(.secondary)
            fingerprintView
            ForEach(statusLines, id: \.self) { line in
                Text(line)
                    .font(TermexDesign.Typography.chromeMeta)
                    .foregroundStyle(.secondary)
            }
            ForEach(warningLines, id: \.self) { line in
                Text(line)
                    .font(TermexDesign.Typography.chromeMeta)
                    .foregroundStyle(.orange)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var fingerprintView: some View {
        if let full = KeyIdentityPresentation.fullFingerprint(fingerprint) {
            Button {
                showsFullFingerprint.toggle()
            } label: {
                Text(showsFullFingerprint ? full : KeyIdentityPresentation.abbreviated(full))
                    .font(TermexDesign.Typography.metadata.monospaced())
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .environment(\.layoutDirection, .leftToRight)
            }
            .buttonStyle(.plain)
            .contextMenu {
                Button("Copy Fingerprint", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = full
                }
            }
        } else {
            Text("Fingerprint unavailable")
                .font(TermexDesign.Typography.metadata)
                .foregroundStyle(.secondary)
        }
    }
}
