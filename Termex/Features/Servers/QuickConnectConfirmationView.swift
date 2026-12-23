import SwiftUI

/// Editable draft shown before any Quick Connect session starts or anything is saved.
struct QuickConnectDraft: Identifiable, Equatable {
    let id = UUID()
    var username: String
    var hostname: String
    var portText: String
    let droppedPassword: Bool

    init(request: QuickConnectRequest) {
        username = request.username ?? ""
        hostname = request.hostname
        portText = request.port.map(String.init) ?? ""
        droppedPassword = request.droppedPassword
    }
}

struct QuickConnectConfirmationView: View {
    @State var draft: QuickConnectDraft
    let servers: [ServerProfile]
    let onOpenSaved: (ServerProfile) -> Void
    let onConnect: (QuickConnectTarget) -> Void
    /// Returns a message when saving failed, so the draft stays open.
    let onSaveAndConnect: (QuickConnectTarget) -> String?
    let onCancel: () -> Void

    @State private var saveError: String?

    private var resolution: Result<QuickConnectTarget, QuickConnectInputError> {
        QuickConnectParser.resolve(
            username: draft.username,
            hostname: draft.hostname,
            portText: draft.portText
        )
    }

    private var target: QuickConnectTarget? {
        if case let .success(target) = resolution { return target }
        return nil
    }

    private var validationMessage: String? {
        if case let .failure(error) = resolution { return error.errorDescription }
        return nil
    }

    private var matchingServer: ServerProfile? {
        guard let target else { return nil }
        return servers.first {
            target.matches(hostname: $0.hostname, username: $0.username, port: $0.port)
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Destination") {
                    TextField("User", text: $draft.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("quickConnect.user")
                    TextField("Host", text: $draft.hostname)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityIdentifier("quickConnect.host")
                    TextField("Port (default 22)", text: $draft.portText)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("quickConnect.port")
                }

                if draft.droppedPassword {
                    Section {
                        Text("The address contained a password. Termex removed it and does not store it. Enter it when the connection asks for it.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .accessibilityIdentifier("quickConnect.droppedPassword")
                    }
                }

                if let message = validationMessage {
                    Section {
                        Label(message, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("quickConnect.error")
                    }
                } else if let target {
                    Section("Resolved") {
                        Text(target.displayAddress)
                            .font(.body.monospaced())
                            .accessibilityIdentifier("quickConnect.resolved")
                        if let matchingServer {
                            Label("Matches saved server \(matchingServer.displayName).", systemImage: "externaldrive.connected.to.line.below")
                        } else {
                            Text("Not saved. Connect uses this destination once; Save & Connect also adds it to your servers.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let saveError {
                    Section {
                        Text(saveError).foregroundStyle(.red)
                    }
                }

                Section {
                    if let target {
                        if let matchingServer {
                            Button("Open saved server \(matchingServer.displayName)") {
                                onOpenSaved(matchingServer)
                            }
                            .accessibilityIdentifier("quickConnect.openSaved")
                        } else {
                            Button("Connect") { onConnect(target) }
                                .accessibilityIdentifier("quickConnect.connect")
                            Button("Save & Connect") {
                                saveError = onSaveAndConnect(target)
                            }
                            .accessibilityIdentifier("quickConnect.saveAndConnect")
                        }
                    }
                }
            }
            .navigationTitle("Quick Connect")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
