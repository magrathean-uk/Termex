import SwiftUI
import UIKit

/// Locks the app when it leaves the foreground, and covers this window while the app is locked or not
/// active. Every root screen needs it, the one for a failed start too.
@MainActor
struct AppLockProtection: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    private let appLock: AppLockCoordinator
    private let notificationCenter: NotificationCenter

    init(appLock: AppLockCoordinator = .shared, notificationCenter: NotificationCenter = .default) {
        self.appLock = appLock
        self.notificationCenter = notificationCenter
    }

    func body(content: Content) -> some View {
        content
            .background {
                AppLockWindowShield(
                    isPresented: appLock.isEnabled && (appLock.isLocked || scenePhase != .active),
                    blocksInput: appLock.isLocked && scenePhase == .active
                )
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    appLock.applicationDidBecomeActive()
                }
            }
            // Posted once the last window has left the foreground. The scene phase is this window's own,
            // and the lock covers every window, so closing one must not lock the others.
            .onReceive(notificationCenter.publisher(for: UIApplication.didEnterBackgroundNotification)) { _ in
                appLock.applicationDidEnterBackground()
            }
            .onAppear {
                if scenePhase == .active {
                    appLock.applicationDidBecomeActive()
                }
            }
    }
}

/// Keeps lock and privacy UI above SwiftUI sheets without discarding their state.
@MainActor
struct AppLockWindowShield: UIViewRepresentable {
    let isPresented: Bool
    let blocksInput: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WindowAnchorView {
        let view = WindowAnchorView()
        view.windowDidChange = { [weak coordinator = context.coordinator] window in
            coordinator?.setHostWindow(window)
        }
        return view
    }

    func updateUIView(_ uiView: WindowAnchorView, context: Context) {
        context.coordinator.update(
            hostWindow: uiView.window,
            isPresented: isPresented,
            blocksInput: blocksInput
        )

        // SwiftUI can perform the first update before the representable has
        // joined its window. Retry once after that attachment turn so a lock
        // that is already active at cold launch does not need another state
        // change before its shield appears.
        Task { @MainActor [weak uiView, weak coordinator = context.coordinator] in
            await Task.yield()
            guard let uiView else { return }
            coordinator?.setHostWindow(uiView.window)
        }
    }

    static func dismantleUIView(_ uiView: WindowAnchorView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator {
        private weak var hostWindow: UIWindow?
        private weak var previousKeyWindow: UIWindow?
        private weak var concealedWindow: UIWindow?
        private var shieldWindow: UIWindow?
        private var isPresented = false
        private var blocksInput = false

        func update(hostWindow: UIWindow?, isPresented: Bool, blocksInput: Bool) {
            self.isPresented = isPresented
            self.blocksInput = blocksInput
            if let hostWindow {
                self.hostWindow = hostWindow
            }
            applyCurrentState()
        }

        func setHostWindow(_ window: UIWindow?) {
            hostWindow = window
            applyCurrentState()
        }

        func teardown() {
            hideShield()
            shieldWindow?.rootViewController = nil
            shieldWindow = nil
            hostWindow = nil
        }

        private func applyCurrentState() {
            guard isPresented else {
                hideShield()
                return
            }
            guard let hostWindow, let scene = hostWindow.windowScene else {
                hideShield()
                return
            }

            let shieldWindow = makeShieldWindow(in: scene)
            updateShieldContent(in: shieldWindow)
            shieldWindow.isHidden = false
            shieldWindow.isUserInteractionEnabled = blocksInput
            conceal(hostWindow)

            if blocksInput {
                makeShieldKey(shieldWindow, in: scene)
            } else if shieldWindow.isKeyWindow {
                restoreKeyWindow()
            }
        }

        private func makeShieldWindow(in scene: UIWindowScene) -> UIWindow {
            if let shieldWindow, shieldWindow.windowScene === scene {
                return shieldWindow
            }

            hideShield()
            let window = UIWindow(windowScene: scene)
            window.windowLevel = UIWindow.Level(rawValue: UIWindow.Level.alert.rawValue + 1)
            window.backgroundColor = .clear
            window.isHidden = true
            shieldWindow = window
            return window
        }

        private func updateShieldContent(in window: UIWindow) {
            let content = AppLockWindowShieldContent(blocksInput: blocksInput)
            if let hostingController = window.rootViewController as? UIHostingController<AppLockWindowShieldContent> {
                hostingController.rootView = content
            } else {
                window.rootViewController = UIHostingController(rootView: content)
            }
        }

        private func makeShieldKey(_ window: UIWindow, in scene: UIWindowScene) {
            if !window.isKeyWindow {
                previousKeyWindow = scene.windows.first(where: { $0 !== window && $0.isKeyWindow }) ?? hostWindow
            }
            window.makeKeyAndVisible()
        }

        /// Takes everything in the window, open sheets included, away from VoiceOver. The shield lies
        /// in a window of its own, so it only covers them for the eye. `nil` gives the content back.
        private func conceal(_ window: UIWindow?) {
            guard concealedWindow !== window else { return }
            concealedWindow?.accessibilityElementsHidden = false
            window?.accessibilityElementsHidden = true
            concealedWindow = window
        }

        private func hideShield() {
            conceal(nil)
            guard let shieldWindow else { return }
            let wasKey = shieldWindow.isKeyWindow
            shieldWindow.isHidden = true
            shieldWindow.isUserInteractionEnabled = false
            if wasKey {
                restoreKeyWindow()
            } else {
                previousKeyWindow = nil
            }
        }

        private func restoreKeyWindow() {
            let keyWindow = previousKeyWindow ?? hostWindow
            previousKeyWindow = nil
            keyWindow?.makeKey()
        }
    }
}

@MainActor
final class WindowAnchorView: UIView {
    var windowDidChange: ((UIWindow?) -> Void)?

    override func didMoveToWindow() {
        super.didMoveToWindow()
        windowDidChange?(window)
    }
}

private struct AppLockWindowShieldContent: View {
    let blocksInput: Bool

    var body: some View {
        Group {
            if blocksInput {
                AppLockOverlay()
                    .accessibilityAddTraits(.isModal)
            } else {
                PrivacyShieldOverlay()
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct PrivacyShieldOverlay: View {
    var body: some View {
        ZStack {
            Color(.systemBackground)
            Image(systemName: "lock.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.secondary)
        }
        .ignoresSafeArea()
    }
}

private struct AppLockOverlay: View {
    @Bindable private var appLock = AppLockCoordinator.shared

    var body: some View {
        ZStack {
            Color(.systemBackground)
                .ignoresSafeArea()
            GeometryReader { geometry in
                ScrollView {
                    lockInstructions
                        .padding(24)
                        .frame(maxWidth: 360)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            Button(appLock.isAuthenticating ? "Unlocking" : "Unlock") {
                Task {
                    await appLock.authenticateIfNeeded()
                }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(appLock.isAuthenticating)
            .padding(24)
        }
    }

    private var lockInstructions: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.fill")
                .font(.largeTitle.weight(.semibold))
            Text("Termex Locked")
                .font(TermexDesign.Typography.display)
            Text("Unlock with \(appLock.biometryName) or your device passcode to return to your sessions.")
                .font(TermexDesign.Typography.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            if let error = appLock.lastErrorMessage {
                Text(error)
                    .font(TermexDesign.Typography.helper)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
    }
}
