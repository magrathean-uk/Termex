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
    /// The last address outside the tunnel that was refused, until the next load starts.
    var blockedAddress: String?
    /// True once a page has replaced the empty view; a later load that ends early leaves that page in place.
    private var hasPage = false

    func retry() {
        phase = .loading
        retryToken += 1
    }

    func loadStarted() {
        phase = .loading
        blockedAddress = nil
    }

    func pageShown() {
        hasPage = true
    }

    func loadFinished() {
        phase = .loaded
    }

    /// A page or a redirect asked for an address outside the tunnel, which was not opened.
    func loadBlocked(_ target: URL) {
        let address = Self.address(of: target)
        blockedAddress = address
        guard !hasPage else { return }
        phase = .failed(
            "The page leads to \(address), which is outside this tunnel, so it was not opened. To see it, start a forward to that address, or change the redirect on the server."
        )
    }

    func loadFailed(_ error: Error) {
        // The load that replaced this one reports for itself.
        guard !Self.isIgnorable(error) else { return }
        guard Self.isInterrupted(error) else {
            phase = .failed(Self.message(for: error))
            return
        }
        if hasPage {
            phase = .loaded
        } else if blockedAddress == nil {
            phase = .failed("The server sent something that the preview cannot show, such as a file to download.")
        }
    }

    /// Loads superseded by another one, for example by Retry, are not failures.
    nonisolated static func isIgnorable(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSURLErrorDomain && ns.code == NSURLErrorCancelled
    }

    /// WebKitErrorFrameLoadInterruptedByPolicyChange: the load ended because its next step was refused.
    nonisolated static func isInterrupted(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == "WebKitErrorDomain" && ns.code == 102
    }

    /// Only the tunnel origin (scheme, host, port) may be navigated to.
    nonisolated static func isAllowedNavigation(_ target: URL, origin: URL) -> Bool {
        target.scheme?.lowercased() == origin.scheme?.lowercased()
            && target.host()?.lowercased() == origin.host()?.lowercased()
            && port(of: target) == port(of: origin)
    }

    /// WebKit leaves the default port out of an address.
    private nonisolated static func port(of url: URL) -> Int? {
        if let port = url.port { return port }
        switch url.scheme?.lowercased() {
        case "http": return 80
        case "https": return 443
        default: return nil
        }
    }

    /// Scheme, host and port only: a path or a query can hold a token.
    private nonisolated static func address(of url: URL) -> String {
        let scheme = url.scheme ?? ""
        guard let host = url.host() else { return "a \(scheme): link" }
        return "\(scheme)://\(host)" + (url.port.map { ":\($0)" } ?? "")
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
                .overlay(alignment: .bottom) { blockedNotice }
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

    /// Without it, a refused link on a page that stays in place would look as if nothing had happened.
    @ViewBuilder
    private var blockedNotice: some View {
        if model.phase == .loaded, let address = model.blockedAddress {
            HStack {
                Text("Not opened, because it is outside this tunnel: \(address)")
                    .font(TermexDesign.Typography.helper)
                Button("Dismiss", systemImage: "xmark") { model.blockedAddress = nil }
                    .labelStyle(.iconOnly)
            }
            .padding()
            .background(.regularMaterial, in: .rect(cornerRadius: 12))
            .padding()
            .accessibilityIdentifier("webPreview.blocked")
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
            // Frames inside a page may show other sites, as its images and scripts already may.
            let isInnerFrame = navigationAction.targetFrame.map { !$0.isMainFrame } ?? false
            guard isInnerFrame || WebTunnelPreviewModel.isAllowedNavigation(target, origin: allowedURL) else {
                decisionHandler(.cancel)
                model.loadBlocked(target)
                return
            }
            decisionHandler(.allow)
        }

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            model.loadStarted()
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            model.pageShown()
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            model.loadFinished()
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            model.loadFailed(error)
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            model.loadFailed(error)
        }
    }
}
