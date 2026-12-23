import SSHCore
import SwiftData
import SwiftUI
@main
struct TermexApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var startup: StartupState
    private let syncMode: SyncMode

    private enum StartupState {
        case ready(ModelContainer)
        case failed(String)
    }

    init() {
        UITestBootstrap.prepareProcess()
        TermexTelemetry.start()
        TranscriptExport.removeLeftovers()
        let mode = SyncMode.current
        syncMode = mode
        _startup = State(initialValue: Self.openStore(syncMode: mode))
    }

    /// Opens the store and starts the services that depend on it. Safe to call
    /// again from Retry: a failure is never cached, and nothing is deleted.
    private static func openStore(syncMode: SyncMode) -> StartupState {
        do {
            let modelContainer = try TermexModelContainerFactory.sharedContainer()
            UITestBootstrap.resetPersistentStateIfNeeded(using: modelContainer)
            RSAKeySupport.registerAlgorithms()
            CrashDiagnosticsStore.shared.start()
            // An archive left when the app ended while the share sheet was open.
            TermexArchiveTransfer.removeLeftoverArchives()
            let demoModeEnabled = AppModeManager.isDemoModeEnabled()
            Task { [modelContainer, demoModeEnabled] in
                await SSHClient.shared.setHostKeyValidator(
                    KnownHostsValidator(container: modelContainer)
                )
                await SSHTransportAdapter.live.setNetworkPolicy(!demoModeEnabled)
            }
            return .ready(modelContainer)
        } catch {
            return .failed(
                StartupRecoveryContent.detail(
                    syncModeName: syncMode.displayName,
                    errorDescription: error.localizedDescription
                )
            )
        }
    }

    var body: some Scene {
        WindowGroup {
            switch startup {
            case .ready(let container):
                ContentGate()
                    .environment(AppModeManager.shared)
                    .modelContainer(container)
                    .modifier(EarlierDataOffer(container: container))
                    .onOpenURL { url in
                        IncomingURLRouter.shared.handle(url)
                    }
            case .failed(let message):
                FatalErrorView(message: message) {
                    startup = Self.openStore(syncMode: syncMode)
                }
            }
        }
        // Here and not in RootView, which is not on screen during onboarding. A launch in the background never
        // becomes active.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active { TermexTelemetry.sceneBecameActive() }
        }
        .commands {
            TerminalCommandMenu()
        }
    }
}

/// Displayed when the app fails to open its data. Leads with what is
/// preserved, then offers a non-destructive retry and support guidance.
struct FatalErrorView: View {
    private let message: String
    private let appLock: AppLockCoordinator
    private let onRetry: () -> Void

    @State private var exportURL: URL?
    @State private var exportError: String?
    @State private var isPreparingExport = false

    init(message: String, appLock: AppLockCoordinator = .shared, onRetry: @escaping () -> Void) {
        self.message = message
        self.appLock = appLock
        self.onRetry = onRetry
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.largeTitle.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(StartupRecoveryContent.title)
                        .font(TermexDesign.Typography.display)
                        .fontWeight(.bold)
                        .multilineTextAlignment(.center)
                    Text(StartupRecoveryContent.preservationNote)
                        .font(TermexDesign.Typography.body)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }

            Section {
                Button(StartupRecoveryContent.retryTitle, systemImage: "arrow.clockwise", action: onRetry)
            }

            Section {
                Button(StartupRecoveryContent.supportTitle, systemImage: "square.and.arrow.up") {
                    Task { await shareDiagnostics() }
                }
                .disabled(isPreparingExport)
                if isPreparingExport {
                    ProgressView("Preparing diagnostics…")
                }
                if let exportError {
                    Text(exportError)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Support")
            } footer: {
                Text(StartupRecoveryContent.supportGuidance)
            }

            Section {
                Text(message)
                    .font(TermexDesign.Typography.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } header: {
                Text("Error reported by the system")
            } footer: {
                Text(StartupRecoveryContent.lastResortNote)
            }
        }
        // App Lock works here too, so that a later retry cannot open an unlocked server list.
        .modifier(AppLockProtection(appLock: appLock))
        .sheet(
            isPresented: Binding(
                get: { exportURL != nil },
                set: { if !$0 { cleanupExport() } }
            )
        ) {
            if let exportURL {
                ActivityView(activityItems: [exportURL])
            }
        }
    }

    private func shareDiagnostics() async {
        exportError = nil
        isPreparingExport = true
        defer { isPreparingExport = false }
        do {
            exportURL = try await DiagnosticsArchiveBuilder.buildArchiveInBackground(
                for: DiagnosticsArchiveRequest(
                    scopeName: "Startup failure",
                    serverID: nil,
                    connectionReport: nil,
                    transcript: nil
                )
            )
        } catch {
            exportError = "Couldn't prepare diagnostics: \(error.localizedDescription)"
        }
    }

    private func cleanupExport() {
        if let exportURL {
            try? FileManager.default.removeItem(at: exportURL)
        }
        exportURL = nil
    }
}
