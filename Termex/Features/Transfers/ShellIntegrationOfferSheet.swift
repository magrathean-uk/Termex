import SwiftUI
import TerminalKit
#if canImport(UIKit)
import UIKit
#endif

/// Formats the remote account a change will be made on, as `user@host`
/// (with `:port` when it isn't 22).
enum RemoteDestinationLabel {
    static func text(username: String, hostname: String, port: Int) -> String {
        let account = username.isEmpty ? hostname : "\(username)@\(hostname)"
        return port == 22 ? account : "\(account):\(port)"
    }
}

/// The operation a shell-integration change performs, so success and failure
/// messages never name the wrong one.
enum ShellIntegrationOperation: Equatable {
    case install
    case remove

    var failureTitle: String {
        switch self {
        case .install: "Install Failed"
        case .remove: "Removal Failed"
        }
    }

    func failureMessage(destination: String, rcPath: String, reason: String) -> String {
        switch self {
        case .install: "Couldn't install shell integration in \(rcPath) on \(destination). \(reason)"
        case .remove: "Couldn't remove shell integration from \(rcPath) on \(destination). \(reason)"
        }
    }

    func successMessage(destination: String, rcPath: String, output: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if self == .remove, trimmed == "Not installed" {
            return "Shell integration is not installed in \(rcPath) on \(destination)."
        }
        let prefix = switch self {
        case .install: "Installed in \(rcPath) on \(destination)."
        case .remove: "Removed from \(rcPath) on \(destination)."
        }
        return trimmed.isEmpty ? prefix : "\(prefix) \(trimmed)"
    }
}

struct ShellIntegrationOfferSheet: View {
    /// Where changes are made, as `user@host`.
    let destination: String
    enum ShellChoice: String, CaseIterable, Identifiable {
        case zsh
        case bash
        case fish

        var id: String { rawValue }
        var title: String { rawValue }
        var rcPath: String {
            ShellIntegrationSnippet.defaultRCPath(forShellName: rawValue) ?? "~/.profile"
        }
        var snippet: String {
            ShellIntegrationSnippet.snippet(forShellName: rawValue) ?? ShellIntegrationSnippet.zsh
        }
    }

    let onInstall: (String, String) async throws -> String
    let onUninstall: (String) async throws -> String

    @Environment(\.dismiss) private var dismiss
    @State private var shell: ShellChoice = .zsh
    @State private var rcPath = ShellChoice.zsh.rcPath
    @State private var isInstalling = false
    @State private var status: String?
    @State private var errorMessage: String?
    @State private var failedOperation: ShellIntegrationOperation = .install

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(destination)
                        .textSelection(.enabled)
                } header: {
                    Text("Destination")
                } footer: {
                    Text("Install and Remove edit the RC file below on this server, not on this device.")
                }

                Section("Shell") {
                    Picker("Shell", selection: $shell) {
                        ForEach(ShellChoice.allCases) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: shell) { _, newValue in
                        rcPath = newValue.rcPath
                    }

                    TextField("RC file", text: $rcPath)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section {
                    Button {
                        install()
                    } label: {
                        if isInstalling {
                            ProgressView()
                        } else {
                            Text("Install on Server")
                        }
                    }
                    .disabled(isInstalling || rcPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Copy Snippet to Clipboard") {
                        copySnippet()
                    }

                    Button("Remove from Server", role: .destructive) {
                        uninstall()
                    }
                    .disabled(isInstalling || rcPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let status {
                    Section {
                        Text(status)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Shell Integration")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") {
                        dismiss()
                    }
                }
            }
            .alert(failedOperation.failureTitle, isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "")
            }
        }
    }

    private func install() {
        let snippet = shell.snippet
        run(.install) { target in try await onInstall(target, snippet) }
    }

    private func uninstall() {
        run(.remove) { target in try await onUninstall(target) }
    }

    private func run(
        _ operation: ShellIntegrationOperation,
        _ action: @escaping (String) async throws -> String
    ) {
        isInstalling = true
        status = nil
        errorMessage = nil
        failedOperation = operation
        let target = rcPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let destination = destination
        Task {
            do {
                let output = try await action(target)
                await MainActor.run {
                    status = operation.successMessage(destination: destination, rcPath: target, output: output)
                    isInstalling = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = operation.failureMessage(
                        destination: destination,
                        rcPath: target,
                        reason: error.localizedDescription
                    )
                    isInstalling = false
                }
            }
        }
    }

    private func copySnippet() {
        #if canImport(UIKit)
        UIPasteboard.general.string = shell.snippet
        status = "Copied"
        #else
        status = "Copy unavailable"
        #endif
    }
}
