import SwiftUI
import WebKit

// Shows a page of the website inside the app.
struct WebView: UIViewRepresentable {
    var html: String
    var baseURL: URL?
    var onNavigate: (String) -> Void = { _ in }

    func makeCoordinator() -> Coordinator { Coordinator(onNavigate: onNavigate) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.userContentController.add(context.coordinator, name: "nav")
        let view = WKWebView(frame: .zero, configuration: config)
        view.isOpaque = false
        view.backgroundColor = UIColor(Theme.paper)
        view.navigationDelegate = context.coordinator
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.onNavigate = onNavigate
        if context.coordinator.loaded != html {
            context.coordinator.loaded = html
            view.loadHTMLString(html, baseURL: baseURL)
        }
    }

    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "nav")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        var onNavigate: (String) -> Void
        var loaded: String?
        init(onNavigate: @escaping (String) -> Void) { self.onNavigate = onNavigate }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            if let page = message.body as? String { onNavigate(page) }
        }

        // Links to other websites open in Safari instead of inside the preview.
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                UIApplication.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}
