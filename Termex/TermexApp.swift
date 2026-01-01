import SwiftUI
import SwiftData

@main
struct TermexApp: App {
    @StateObject private var containerProvider = ModelContainerProvider()
    @AppStorage(SettingsDefaults.appAppearanceKey) private var appAppearance: String = "system"

    var body: some Scene {
        WindowGroup {
            if let container = containerProvider.container {
                RootView()
                    .modelContainer(container)
                    .preferredColorScheme(appearance)
            } else {
                StartupFailureView(
                    errorMessage: containerProvider.errorMessage,
                    onRetry: containerProvider.retry,
                    onReset: containerProvider.resetAndRetry
                )
                .preferredColorScheme(appearance)
            }
        }
    }

    private var appearance: ColorScheme? {
        switch appAppearance {
        case "light": return .light
        case "dark": return .dark
        default: return nil
        }
    }
}
