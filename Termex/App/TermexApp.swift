import SSHCore
import SwiftData
import SwiftUI
@main
struct TermexApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let container: ModelContainer?
    private let initError: String?
    private let syncMode: SyncMode

    init() {
        UITestBootstrap.prepareProcess()
        syncMode = SyncMode.current
        do {
            let modelContainer = try TermexModelContainerFactory.sharedContainer()
            UITestBootstrap.resetPersistentStateIfNeeded(using: modelContainer)
            container = modelContainer
            initError = nil
            RSAKeySupport.registerAlgorithms()
            CrashDiagnosticsStore.shared.start()
            let demoModeEnabled = SubscriptionManager.isDemoModeEnabled()
            Task { [modelContainer, demoModeEnabled] in
                await SSHClient.shared.setHostKeyValidator(
                    KnownHostsValidator(container: modelContainer)
                )
                await SSHTransportAdapter.live.setNetworkPolicy(!demoModeEnabled)
            }
        } catch {
            container = nil
            initError = "Failed to initialize database (\(syncMode.displayName)): \(error.localizedDescription)"
        }
    }

    var body: some Scene {
        WindowGroup {
            if let container {
                ContentGate()
                    .environment(SubscriptionManager.shared)
                    .modelContainer(container)
                    .onOpenURL { url in
                        IncomingURLRouter.shared.handle(url)
                    }
            } else {
                FatalErrorView(message: initError ?? "Unknown initialization error")
            }
        }
    }}

/// Displayed when app fails to initialize
private struct FatalErrorView: View {
    let message: String

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 64))
                .foregroundStyle(.red)
            Text("Termex Failed to Start")
                .font(.title2)
                .fontWeight(.bold)
            Text(message)
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)
            Text("Try reinstalling the app or contact support.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding()
    }
}
