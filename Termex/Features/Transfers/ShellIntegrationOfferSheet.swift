import SwiftUI
import TerminalKit
#if canImport(UIKit)
import UIKit
#endif

struct ShellIntegrationOfferSheet: View {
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

    var body: some View {
        NavigationStack {
            Form {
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
                            Text("Install")
                        }
                    }
                    .disabled(isInstalling || rcPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    Button("Copy Snippet") {
                        copySnippet()
                    }

                    Button("Uninstall", role: .destructive) {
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
            .alert("Install Failed", isPresented: Binding(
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
        isInstalling = true
        status = nil
        errorMessage = nil
        let target = rcPath.trimmingCharacters(in: .whitespacesAndNewlines)
        let snippet = shell.snippet
        Task {
            do {
                let output = try await onInstall(target, snippet)
                await MainActor.run {
                    status = output
                    isInstalling = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isInstalling = false
                }
            }
        }
    }

    private func uninstall() {
        isInstalling = true
        status = nil
        errorMessage = nil
        let target = rcPath.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let output = try await onUninstall(target)
                await MainActor.run {
                    status = output
                    isInstalling = false
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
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
