import SwiftUI

struct AppLockSettingsView: View {
    @Bindable private var coordinator = AppLockCoordinator.shared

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
                Toggle("Require Face ID / Touch ID on return", isOn: $coordinator.isEnabled)
                    .disabled(!coordinator.isBiometricAvailable && !coordinator.isEnabled)

                Text(coordinator.settingsDescription)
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
    }
}
