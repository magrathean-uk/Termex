import SwiftUI
import UIKit

/// Presents this window's first host-key prompt as a native sheet from the top of
/// its presentation stack. Hosting it in UIKit lets it appear over an existing
/// sheet, and the sheet's own scrolling and keyboard handling keep details and
/// decisions reachable.
struct KnownHostsPromptPresenter: View {
    var coordinator: KnownHostsPromptCoordinator

    var body: some View {
        KnownHostsPromptAnchor(
            requestIDs: coordinator.requests.map(\.id),
            registeredScenes: coordinator.registeredSceneIDs,
            coordinator: coordinator
        )
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
    }
}

private struct KnownHostsPromptAnchor: UIViewRepresentable {
    // Both only make SwiftUI update the anchor when they change.
    let requestIDs: [UUID]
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
        context.coordinator.update(window: uiView.window)
    }

    static func dismantleUIView(_ uiView: WindowAnchorView, coordinator: Presenter) {
        coordinator.teardown()
    }

    @MainActor
    final class Presenter {
        private let coordinator: KnownHostsPromptCoordinator
        private weak var window: UIWindow?
        private var sceneID: String?
        private var controller: KnownHostsPromptController?
        private var retryTask: Task<Void, Never>?

        init(coordinator: KnownHostsPromptCoordinator) {
            self.coordinator = coordinator
        }

        func update(window: UIWindow?) {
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

        private func apply() {
            guard let sceneID, let request = coordinator.requestToShow(in: sceneID) else {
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
                guard coordinator.isWaiting(request) else { return }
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
            request: request.trustRequest,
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
    let request: KnownHostTrustRequest
    let onResolve: (Bool) -> Void

    @State private var copied = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("Host", value: "\(request.hostname):\(request.port)")
                        .textSelection(.enabled)
                    if !request.jumpHosts.isEmpty {
                        LabeledContent("Through", value: request.jumpHosts.joined(separator: ", then "))
                            .textSelection(.enabled)
                            .accessibilityIdentifier("knownHostsPrompt.jumpHosts")
                    }
                    LabeledContent("Key type", value: request.keyType)
                } header: {
                    Text("Destination")
                } footer: {
                    if !request.jumpHosts.isEmpty {
                        Text("Termex stores one key for each address and port. A different server with the same address behind another jump host will be reported as a changed key.")
                    }
                }

                Section {
                    Text(request.fingerprint)
                        .font(TermexDesign.Typography.body.monospaced())
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("knownHostsPrompt.fingerprint")
                    Button(copied ? "Copied" : "Copy Fingerprint", systemImage: copied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = request.fingerprint
                        copied = true
                    }
                } header: {
                    Text("Received fingerprint")
                } footer: {
                    Text("This host has not been trusted before. Trust it only if the fingerprint matches the server you intended to reach. Trusting saves this key for \(request.hostname):\(request.port) and the connection then continues.")
                }

                if let sshfpResult = request.sshfpResult {
                    Section("SSHFP check") {
                        Label(
                            sshfpResult.message,
                            systemImage: sshfpResult == .matches ? "checkmark.seal" : "exclamationmark.triangle"
                        )
                        .accessibilityIdentifier("knownHostsPrompt.sshfp")
                    }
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
