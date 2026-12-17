import SwiftUI

/// The Settings row for the person's choice, on by default. Apps with crash reports use magrathean-telemetry's
/// `TelemetrySettingsSection`, which shows this with `includesCrashReports: true`.
public struct SharingSettingsSection: View {
    private let appName: String
    private let includesCrashReports: Bool
    @AppStorage(TelemetryConsent.defaultsKey) private var enabled = true

    public init(appName: String, includesCrashReports: Bool = false) {
        self.appName = appName
        self.includesCrashReports = includesCrashReports
    }

    public var body: some View {
        Section {
            Toggle(isOn: Binding(get: { enabled }, set: { TelemetryConsent.setEnabled($0) })) {
                if includesCrashReports {
                    Text("Share anonymous usage and crash data")
                } else {
                    Text("Share anonymous usage data")
                }
            }
            .accessibilityIdentifier("telemetry.share")
        } footer: {
            if includesCrashReports {
                Text("Crash reports and usage counts help fix and improve \(appName). They carry no name, account, "
                    + "device or advertising ID and no IP address, and nothing you type or store. Turning this off "
                    + "deletes anything not yet sent.")
            } else {
                Text("Usage counts help improve \(appName). They carry no name, account, device or advertising ID "
                    + "and no IP address, and nothing you type or store. Turning this off deletes anything not yet "
                    + "sent.")
            }
        }
    }
}
