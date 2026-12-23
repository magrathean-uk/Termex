import SwiftUI
import UIKit

/// Shows `TransferEngineRegistry.overwritePrompt` from the top of the
/// presentation stack, so the conflict sheet appears over Files, Transfers or
/// any other sheet. A SwiftUI `.sheet` on one view fails silently while that
/// view is already presenting, which would leave the transfer waiting forever.
struct OverwritePromptPresenter: View {
    var registry: TransferEngineRegistry

    var body: some View {
        OverwritePromptAnchor(prompt: registry.overwritePrompt, registry: registry)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
    }
}

private struct OverwritePromptAnchor: UIViewRepresentable {
    let prompt: OverwritePrompt?
    let registry: TransferEngineRegistry

    func makeCoordinator() -> Coordinator {
        Coordinator(registry: registry)
    }

    func makeUIView(context: Context) -> WindowAnchorView {
        let view = WindowAnchorView()
        view.windowDidChange = { [weak coordinator = context.coordinator] window in
            coordinator?.setWindow(window)
        }
        return view
    }

    func updateUIView(_ uiView: WindowAnchorView, context: Context) {
        context.coordinator.update(prompt: prompt, window: uiView.window)
    }

    static func dismantleUIView(_ uiView: WindowAnchorView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    @MainActor
    final class Coordinator {
        private weak var registry: TransferEngineRegistry?
        private weak var window: UIWindow?
        private var prompt: OverwritePrompt?
        private var controller: OverwritePromptController?
        private var retryTask: Task<Void, Never>?

        init(registry: TransferEngineRegistry) {
            self.registry = registry
        }

        func update(prompt: OverwritePrompt?, window: UIWindow?) {
            self.prompt = prompt
            if let window {
                self.window = window
            }
            apply()
        }

        func setWindow(_ window: UIWindow?) {
            if let window {
                self.window = window
            }
            apply()
        }

        func teardown() {
            retryTask?.cancel()
            retryTask = nil
            prompt = nil
            apply()
        }

        private func apply() {
            guard let prompt else {
                retryTask?.cancel()
                retryTask = nil
                dismissController()
                return
            }
            if let controller, controller.promptID == prompt.id {
                return
            }
            // A different prompt replaced the shown one (resolved elsewhere).
            dismissController()
            present(prompt)
        }

        private func present(_ prompt: OverwritePrompt) {
            retryTask?.cancel()
            retryTask = nil
            guard let presenter = topPresenter() else {
                scheduleRetry()
                return
            }
            let promptID = prompt.id
            let controller = OverwritePromptController(prompt: prompt) { [weak registry] decision in
                registry?.resolveOverwritePrompt(id: promptID, with: decision)
            }
            presenter.present(controller, animated: true)
            // UIKit refuses (with only a log line) while another presentation
            // is still animating; try again once it settles.
            guard controller.presentingViewController != nil else {
                scheduleRetry()
                return
            }
            self.controller = controller
        }

        private func dismissController() {
            guard let controller else { return }
            self.controller = nil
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
private final class OverwritePromptController: UIHostingController<OverwriteSheet> {
    let promptID: UUID
    private let onResolve: (OverwritePolicy.UIDecision) -> Void

    init(prompt: OverwritePrompt, onResolve: @escaping (OverwritePolicy.UIDecision) -> Void) {
        promptID = prompt.id
        self.onResolve = onResolve
        super.init(rootView: OverwriteSheet(
            path: prompt.path, batchSize: prompt.batchSize, canReplace: prompt.canReplace, onResolve: onResolve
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

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        // Swipe-down, or the sheet underneath going away, ends the prompt as
        // Skip so the waiting transfer always resumes. Button choices have
        // already resolved it, and the registry ignores repeats.
        if presentedViewController == nil {
            onResolve(.cancel)
        }
    }
}
