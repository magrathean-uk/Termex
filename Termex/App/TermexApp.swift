import SSHCore
import SwiftData
import SwiftUI
#if os(macOS)
import AppKit
#endif
@main
struct TermexApp: App {
    @Environment(\.scenePhase) private var scenePhase
    private let container: ModelContainer?
    private let initError: String?
    private let syncMode: SyncMode
    #if os(macOS)
    @NSApplicationDelegateAdaptor(TermexAppDelegate.self) private var appDelegate
    #endif

    init() {
        UITestBootstrap.prepareProcess()
        syncMode = SyncMode.current
        do {
            let configuration = ModelConfiguration(
                "SyncedData",
                schema: TermexModelSchemas.synced,
                cloudKitDatabase: syncMode.cloudKitDatabase
            )
            let localConfiguration = ModelConfiguration(
                "LocalData",
                schema: TermexModelSchemas.local,
                cloudKitDatabase: .none
            )
            let modelContainer = try ModelContainer(
                for: TermexModelSchemas.all,
                configurations: [configuration, localConfiguration]
            )
            UITestBootstrap.resetPersistentStateIfNeeded(using: modelContainer)
            container = modelContainer
            initError = nil
            RSAKeySupport.registerAlgorithms()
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
                    .task {
                        await LocalNetworkPermissionTrigger.requestAtLaunchIfNeeded()
                    }
                    .onChange(of: scenePhase) { _, phase in
                        if phase == .background {
                            TransferEngineRegistry.shared.livenessGuard.handleAppDidEnterBackground()
                        }
                    }
            } else {
                FatalErrorView(message: initError ?? "Unknown initialization error")
            }
        }
    }}

#if os(macOS)
private final class TermexAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        TransferEngineRegistry.shared.livenessGuard.confirmAndTerminate() ? .terminateNow : .terminateCancel
    }
}
#endif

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
