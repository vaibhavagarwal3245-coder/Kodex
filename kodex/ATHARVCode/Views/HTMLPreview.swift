import SwiftUI
import WebKit

struct HTMLPreview: UIViewRepresentable {
    let projectURL: URL

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.055, green: 0.067, blue: 0.09, alpha: 1)
        webView.scrollView.backgroundColor = webView.backgroundColor
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let index = projectURL.appendingPathComponent("index.html")
        if FileManager.default.fileExists(atPath: index.path) {
            webView.loadFileURL(index, allowingReadAccessTo: projectURL)
        } else {
            webView.loadHTMLString("<html><body style='background:#111827;color:white;font-family:sans-serif;padding:24px'><h2>index.html not found</h2></body></html>", baseURL: projectURL)
        }
    }
}
