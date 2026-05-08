import SwiftUI
import WebKit

struct WebTunnelPreviewView: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WebTunnelPreviewRepresentable(url: url)
                .ignoresSafeArea(.container, edges: .bottom)
                .navigationTitle(url.host() ?? "Preview")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            dismiss()
                        }
                    }
                }
                .accessibilityIdentifier("webPreview.sheet")
        }
    }
}

private struct WebTunnelPreviewRepresentable: UIViewRepresentable {
    let url: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard webView.url != url else { return }
        webView.load(URLRequest(url: url))
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(allowedURL: url)
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        let allowedURL: URL

        init(allowedURL: URL) {
            self.allowedURL = allowedURL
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
            let allowed = target.scheme == allowedURL.scheme
                && target.host == allowedURL.host
                && target.port == allowedURL.port
            decisionHandler(allowed ? .allow : .cancel)
        }
    }
}
