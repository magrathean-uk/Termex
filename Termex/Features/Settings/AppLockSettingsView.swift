import SwiftUI

struct AppLockSettingsView: View {
    @Bindable private var coordinator = AppLockCoordinator.shared

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "faceid")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 40, height: 40)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Protect Termex when you come back.")
                            .font(.headline)
                        Text("Use Face ID or Touch ID before showing saved servers, keys, and recent sessions.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
            }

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
