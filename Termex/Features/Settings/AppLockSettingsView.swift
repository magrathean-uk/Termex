import SwiftUI

struct AppLockSettingsView: View {
    private let coordinator = AppLockCoordinator.shared

    private var isEnabledBinding: Binding<Bool> {
        Binding(
            get: { coordinator.isEnabled },
            set: { isOn in
                if isOn {
                    coordinator.isEnabled = true
                } else {
                    Task { await coordinator.turnOff() }
                }
            }
        )
    }

    var body: some View {
        Form {
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Protect Termex when you come back.")
                            .font(TermexDesign.Typography.rowTitle)
                        Text("Use Face ID or Touch ID before showing saved servers, keys, and recent sessions.")
                            .font(TermexDesign.Typography.helper)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "faceid")
                        .font(.title2)
                        .foregroundStyle(.tint)
                }
                .padding(.vertical, 4)
            }

            Section("Unlock") {
                Toggle("Require Face ID / Touch ID on return", isOn: isEnabledBinding)
                    // Reading `isAuthenticating` also redraws the switch when the lock stays on.
                    .disabled(coordinator.isAuthenticating || (!coordinator.isBiometricAvailable && !coordinator.isEnabled))

                if let message = coordinator.turnOffMessage {
                    Text(message)
                        .font(TermexDesign.Typography.helper)
                        .foregroundStyle(.red)
                        .accessibilityIdentifier("appLock.turnOffMessage")
                }

                Text(coordinator.settingsDescription)
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
                Text("Siri and Shortcuts still show the names of servers and snippets. While App Lock is on, they do not show addresses, login names or commands.")
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
            }

            if let error = coordinator.lastErrorMessage, coordinator.isLocked || !coordinator.isBiometricAvailable {
                Section("Status") {
                    Text(error)
                        .font(TermexDesign.Typography.helper)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("App Lock")
        .onAppear {
            coordinator.refreshAvailability()
        }
        .onDisappear {
            coordinator.turnOffMessage = nil
        }
    }
}
