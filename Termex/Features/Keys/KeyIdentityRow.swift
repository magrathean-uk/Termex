import Foundation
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

    /// The `authorized_keys` line, or nil for a record stored without its public key.
    static func publicKeyLine(for key: KeyRecord) -> String? {
        guard let publicKeyData = key.publicKeyData else { return nil }
        // The whole key must stay on one line: a line break would start a second entry.
        let comment = (key.comment ?? key.displayName).components(separatedBy: .newlines).joined(separator: " ")
        return [key.keyType, publicKeyData.base64EncodedString(), comment].joined(separator: " ")
    }

    static func serverNames(using key: KeyRecord, in servers: [ServerProfile]) -> [String] {
        servers
            .filter { $0.authMode != .password && $0.preferredKeyIDs.contains(key.keychainID) }
            .map(\.displayName)
    }

    /// Servers that have the certificate selected, or select none and use a key it is attached to.
    static func serverNames(
        using certificate: CertificateRecord,
        keys: [KeyRecord],
        in servers: [ServerProfile]
    ) -> [String] {
        let attachedKeyIDs = Set(keys.filter { $0.certificateIDs.contains(certificate.id) }.map(\.keychainID))
        return servers.filter { server in
            guard server.authMode != .password else { return false }
            let selected = server.preferredCertificateIDs
            return selected.isEmpty
                ? !attachedKeyIDs.isDisjoint(with: server.preferredKeyIDs)
                : selected.contains(certificate.id)
        }
        .map(\.displayName)
    }

    enum KeyLocation {
        case stored
        case secureEnclave
        case missingOnThisDevice
    }

    static func keyDeletionMessage(
        servers: [String],
        keepsCopy: Bool,
        location: KeyLocation,
        syncMode: SyncMode
    ) -> String {
        guard !keepsCopy else {
            return "Another entry for this key stays. The private key is kept and servers can still use it."
        }
        let syncs = syncMode == .appleCloud
        var parts = [
            servers.isEmpty
                ? "No server has this key selected, but servers without a selected key may use it too."
                : "Used by \(nameList(servers)). You may no longer be able to log in there."
        ]
        switch location {
        case .stored:
            parts.append("The private key is deleted from this device.")
        case .secureEnclave:
            parts.append("The private key exists only in the Secure Enclave of this device and can never be restored.")
        case .missingOnThisDevice:
            parts.append(syncs
                ? "The private key is not on this device. Another device may still hold it, but can no longer use it once this entry is gone."
                : "The private key is not on this device.")
        }
        if syncs {
            parts.append("The key also disappears from iCloud and from every other device that syncs with it.")
        }
        parts.append("This cannot be undone.")
        return parts.joined(separator: " ")
    }

    static func certificateDeletionMessage(servers: [String], keepsCopy: Bool, syncMode: SyncMode) -> String {
        guard !keepsCopy else {
            return "Another entry for this certificate stays, so servers can still use it."
        }
        var parts = [
            servers.isEmpty
                ? "No server has this certificate selected."
                : "Used by \(nameList(servers)). You may no longer be able to log in there."
        ]
        if syncMode == .appleCloud {
            parts.append("The certificate also disappears from iCloud and from every other device that syncs with it.")
        }
        parts.append("To use it again you need its file.")
        return parts.joined(separator: " ")
    }

    private static func nameList(_ names: [String]) -> String {
        guard names.count > 5 else { return names.joined(separator: ", ") }
        return names.prefix(5).joined(separator: ", ") + " and \(names.count - 5) more"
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
