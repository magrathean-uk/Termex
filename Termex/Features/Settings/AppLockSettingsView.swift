import SwiftUI

struct AppLockSettingsView: View {
    @Bindable private var coordinator = AppLockCoordinator.shared

    var body: some View {
        Form {
            Section("Unlock") {
                Toggle("Require Face ID / Touch ID on return", isOn: $coordinator.isEnabled)
                    .disabled(!coordinator.isBiometricAvailable && !coordinator.isEnabled)

                Text(coordinator.settingsDescription)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let error = coordinator.lastErrorMessage, coordinator.isLocked || !coordinator.isBiometricAvailable {
                Section("Status") {
                    Text(error)
                        .font(.footnote)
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
