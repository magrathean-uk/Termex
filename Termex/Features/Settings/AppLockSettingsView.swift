import SwiftUI

struct AppLockSettingsView: View {
    @Bindable private var coordinator = AppLockCoordinator.shared

    var body: some View {
        Form {
            Section {
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: "faceid")
                        .font(.system(size: TermexDesign.Icon.feature, weight: .semibold))
                        .frame(width: TermexDesign.Control.minTapSize, height: TermexDesign.Control.minTapSize)
                        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: TermexDesign.Radius.control, style: .continuous))

                    VStack(alignment: .leading, spacing: 4) {
                        Text("Protect Termex when you come back.")
                            .font(TermexDesign.Typography.rowTitle)
                        Text("Use Face ID or Touch ID before showing saved servers, keys, and recent sessions.")
                            .font(TermexDesign.Typography.helper)
                            .foregroundStyle(.secondary)
                    }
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
