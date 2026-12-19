import SwiftUI
import UIKit

/// Presents the pending host-key prompt as a native sheet from the top of the
/// presentation stack of the scene that requested verification. Hosting it in
/// UIKit lets it appear over an existing sheet, and the sheet's own scrolling
/// and keyboard handling keep details and decisions reachable.
struct KnownHostsPromptPresenter: View {
    var coordinator: KnownHostsPromptCoordinator

    var body: some View {
        KnownHostsPromptAnchor(
            request: coordinator.pendingRequest,
            registeredScenes: coordinator.registeredSceneIDs,
            coordinator: coordinator
        )
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

private struct KnownHostsPromptAnchor: UIViewRepresentable {
    let request: KnownHostPromptRequest?
    let registeredScenes: Set<String>
    let coordinator: KnownHostsPromptCoordinator

    func makeCoordinator() -> Presenter {
        Presenter(coordinator: coordinator)
    }

    func makeUIView(context: Context) -> WindowAnchorView {
        let view = WindowAnchorView()
        view.windowDidChange = { [weak presenter = context.coordinator] window in
            presenter?.setWindow(window)
        }
        return view
    }

    func updateUIView(_ uiView: WindowAnchorView, context: Context) {
        context.coordinator.update(request: request, window: uiView.window)
    }

    static func dismantleUIView(_ uiView: WindowAnchorView, coordinator: Presenter) {
        coordinator.teardown()
    }

    @MainActor
    final class Presenter {
        private let coordinator: KnownHostsPromptCoordinator
        private weak var window: UIWindow?
        private var sceneID: String?
        private var request: KnownHostPromptRequest?
        private var controller: KnownHostsPromptController?
        private var retryTask: Task<Void, Never>?

        init(coordinator: KnownHostsPromptCoordinator) {
            self.coordinator = coordinator
        }

        func update(request: KnownHostPromptRequest?, window: UIWindow?) {
            self.request = request
            if let window { attach(window) }
            apply()
        }

        func setWindow(_ window: UIWindow?) {
            if let window {
                attach(window)
            } else {
                detachScene()
            }
            apply()
        }

        func teardown() {
            retryTask?.cancel()
            retryTask = nil
            request = nil
            // Close our sheet first: dismissing resolves it as Cancel.
            dismissController()
            detachScene()
        }

        private func attach(_ window: UIWindow) {
            self.window = window
            let id = window.windowScene?.session.persistentIdentifier
            guard id != sceneID else { return }
            detachScene()
            sceneID = id
            if let id { coordinator.registerScene(id) }
        }

        private func detachScene() {
            if let sceneID { coordinator.unregisterScene(sceneID) }
            sceneID = nil
        }

        private var ownsPrompt: Bool {
            guard let request, let sceneID else { return false }
            return KnownHostsPromptCoordinator.owningScene(
                requested: request.sceneID,
                foreground: KnownHostsPromptCoordinator.foregroundSceneID(),
                registered: coordinator.registeredSceneIDs
            ) == sceneID
        }

        private func apply() {
            guard let request, ownsPrompt else {
                retryTask?.cancel()
                retryTask = nil
                dismissController()
                return
            }
            if let controller, controller.requestID == request.id { return }
            dismissController()
            present(request)
        }

        private func present(_ request: KnownHostPromptRequest) {
            retryTask?.cancel()
            retryTask = nil
            guard let presenter = topPresenter() else {
                scheduleRetry()
                return
            }
            let coordinator = coordinator
            let controller = KnownHostsPromptController(request: request) { approved in
                // Ignore repeats (e.g. the dismissal that follows a button).
                guard coordinator.pendingRequest?.id == request.id else { return }
                coordinator.respond(to: request, approved: approved)
            }
            presenter.present(controller, animated: true)
            guard controller.presentingViewController != nil else {
                scheduleRetry()
                return
            }
            self.controller = controller
        }

        private func dismissController() {
            guard let controller else { return }
            self.controller = nil
            controller.detach()
            if controller.presentingViewController != nil, !controller.isBeingDismissed {
                controller.dismiss(animated: true)
            }
        }

        private func topPresenter() -> UIViewController? {
            var top = window?.rootViewController
            while let presented = top?.presentedViewController {
                top = presented
            }
            guard let top,
                  top.viewIfLoaded?.window != nil,
                  !top.isBeingPresented,
                  !top.isBeingDismissed
            else {
                return nil
            }
            return top
        }

        private func scheduleRetry() {
            retryTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.apply()
            }
        }
    }
}

@MainActor
private final class KnownHostsPromptController: UIHostingController<KnownHostVerificationSheet> {
    let requestID: UUID
    private var onResolve: ((Bool) -> Void)?

    init(request: KnownHostPromptRequest, onResolve: @escaping (Bool) -> Void) {
        requestID = request.id
        self.onResolve = onResolve
        super.init(rootView: KnownHostVerificationSheet(
            hostname: request.hostname,
            port: request.port,
            keyType: request.keyType,
            fingerprint: request.fingerprint,
            onResolve: onResolve
        ))
        modalPresentationStyle = .pageSheet
        if let sheet = sheetPresentationController {
            sheet.detents = [.medium(), .large()]
            sheet.prefersGrabberVisible = true
        }
    }

    @available(*, unavailable)
    @MainActor required dynamic init?(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Stops the swipe-down/teardown callback once the presenter has already
    /// decided to dismiss this controller itself.
    func detach() {
        onResolve = nil
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Swipe-down, or the sheet underneath going away, is a Cancel.
        if presentedViewController == nil {
            onResolve?(false)
        }
    }
}

struct KnownHostVerificationSheet: View {
    let hostname: String
    let port: Int
    let keyType: String
    let fingerprint: String
    let onResolve: (Bool) -> Void

    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Destination") {
                    LabeledContent("Host", value: "\(hostname):\(port)")
                        .textSelection(.enabled)
                    LabeledContent("Key type", value: keyType)
                }

                Section {
                    Text(fingerprint)
                        .font(TermexDesign.Typography.body.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("knownHostsPrompt.fingerprint")
                    Button(copied ? "Copied" : "Copy Fingerprint", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = fingerprint
                        copied = true
                    }
                } header: {
                    Text("Received fingerprint")
                } footer: {
                    Text("This host has not been trusted before. Trust it only if the fingerprint matches the server you intended to reach. Trusting saves this key for \(hostname):\(port) and the connection then continues.")
                }
            }
            .navigationTitle("Verify Host Key")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { onResolve(false) }
                        .accessibilityIdentifier("knownHostsPrompt.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Trust") { onResolve(true) }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("knownHostsPrompt.trust")
                }
            }
        }
        .accessibilityIdentifier("knownHostsPrompt")
    }
}
