import SwiftUI
import UIKit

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

        private func hideShield() {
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
                .font(.system(size: TermexDesign.Icon.feature, weight: .semibold))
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
                .font(.system(size: TermexDesign.Icon.emptyState, weight: .semibold))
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
