import SSHCore
import SwiftData
import SwiftUI
#if os(macOS)
import AppKit
#endif
#if canImport(Sentry)
import Sentry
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
        Self.startSentryIfConfigured()
        syncMode = SyncMode.current
        let syncedSchema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
            Snippet.self,
        ])
        let transferSchema = Schema([
            TransferRecord.self,
        ])
        let schema = Schema([
            ServerProfile.self,
            KeyRecord.self,
            CertificateRecord.self,
            KnownHostRecord.self,
            Workplace.self,
            Snippet.self,
            TransferRecord.self,
        ])
        do {
            let configuration = ModelConfiguration(
                "SyncedData",
                schema: syncedSchema,
                cloudKitDatabase: syncMode.cloudKitDatabase
            )
            let transferConfiguration = ModelConfiguration(
                "TransferHistory",
                schema: transferSchema
            )
            let modelContainer = try ModelContainer(for: schema, configurations: [configuration, transferConfiguration])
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
    }

    private static func startSentryIfConfigured() {
        #if canImport(Sentry)
        guard ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] != "1" else {
            return
        }

        let rawDSN = (Bundle.main.object(forInfoDictionaryKey: "SENTRY_DSN") as? String)
            ?? ProcessInfo.processInfo.environment["SENTRY_DSN"]
            ?? ""
        let dsn = rawDSN.trimmingCharacters(in: .whitespacesAndNewlines)
        guard dsn.isEmpty == false else {
            return
        }

        SentrySDK.start { options in
            options.dsn = dsn
            options.debug = false
            options.enableSwizzling = false
            options.sendDefaultPii = false
            options.tracesSampleRate = 0.1
            options.configureProfiling = { profiling in
                profiling.lifecycle = .trace
                profiling.sessionSampleRate = 0.01
            }
        }
        #endif
    }
}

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
