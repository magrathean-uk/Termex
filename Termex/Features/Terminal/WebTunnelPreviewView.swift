import Observation
import SwiftUI
import WebKit

/// Load state shown over the preview so a slow or failed load is never read as an empty success.
@MainActor
@Observable
final class WebTunnelPreviewModel {
    enum Phase: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    var phase: Phase = .loading
    /// Bumped by Retry; the representable reloads when it changes.
    var retryToken = 0

    func retry() {
        phase = .loading
        retryToken += 1
    }

    /// Cancelled loads (navigation blocked by policy, superseded by a redirect) are not failures.
    nonisolated static func isIgnorable(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled { return true }
        // WebKitErrorFrameLoadInterruptedByPolicyChange
        if ns.domain == "WebKitErrorDomain" && ns.code == 102 { return true }
        return false
    }

    /// Only the tunnel origin (scheme, host, port) may be navigated to.
    nonisolated static func isAllowedNavigation(_ target: URL, origin: URL) -> Bool {
        target.scheme?.lowercased() == origin.scheme?.lowercased()
            && target.host()?.lowercased() == origin.host()?.lowercased()
            && target.port == origin.port
    }

    nonisolated static func message(for error: Error) -> String {
        let text = (error as NSError).localizedDescription
        return text.isEmpty ? "The preview could not be loaded." : text
    }
}

struct WebTunnelPreviewView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var model = WebTunnelPreviewModel()

    var body: some View {
        NavigationStack {
            WebTunnelPreviewRepresentable(url: url, model: model)
                .ignoresSafeArea(.container, edges: .bottom)
                .overlay { stateOverlay }
                .navigationTitle(url.host() ?? "Preview")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Close") {
                            dismiss()
                        }
                        .accessibilityIdentifier("webPreview.close")
                    }
                }
                .accessibilityIdentifier("webPreview.sheet")
        }
    }

    @ViewBuilder
    private var stateOverlay: some View {
        switch model.phase {
        case .loading:
            ProgressView("Loading preview…")
                .padding()
                .background(.regularMaterial, in: .rect(cornerRadius: 12))
                .accessibilityIdentifier("webPreview.loading")
        case .loaded:
            EmptyView()
        case let .failed(message):
            ContentUnavailableView {
                Label("Preview failed", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Retry") { model.retry() }
                    .accessibilityIdentifier("webPreview.retry")
                Button("Close") { dismiss() }
            }
            .background(.background)
            .accessibilityIdentifier("webPreview.failed")
        }
    }
}

private struct WebTunnelPreviewRepresentable: UIViewRepresentable {
    let url: URL
    let model: WebTunnelPreviewModel

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        context.coordinator.loadedURL = url
        context.coordinator.handledRetryToken = model.retryToken
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.model = model
        // Compare with what we asked for, not webView.url: after an in-origin
        // redirect webView.url differs and would reload the initial URL (#47).
        if coordinator.loadedURL != url {
            coordinator.loadedURL = url
            coordinator.allowedURL = url
            webView.load(URLRequest(url: url))
        } else if coordinator.handledRetryToken != model.retryToken {
            coordinator.handledRetryToken = model.retryToken
            webView.load(URLRequest(url: url))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(allowedURL: url, model: model)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var allowedURL: URL
        var loadedURL: URL?
        var handledRetryToken = 0
        var model: WebTunnelPreviewModel

        init(allowedURL: URL, model: WebTunnelPreviewModel) {
            self.allowedURL = allowedURL
            self.model = model
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let target = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            decisionHandler(WebTunnelPreviewModel.isAllowedNavigation(target, origin: allowedURL) ? .allow : .cancel)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            model.phase = .loading
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.phase = .loaded
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            fail(error)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            fail(error)
        }

        private func fail(_ error: Error) {
            // Blocked links are cancelled before a load starts and leave the page as it was.
            guard !WebTunnelPreviewModel.isIgnorable(error) else { return }
            model.phase = .failed(WebTunnelPreviewModel.message(for: error))
        }
    }
}
