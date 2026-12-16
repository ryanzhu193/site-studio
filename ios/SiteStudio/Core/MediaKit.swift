import Foundation
import UIKit
import WebKit

extension GitHub {
    /// A file from the website (any kind, such as a Word file), as base64 text.
    func fileBase64(_ path: String, ref: String) async throws -> String {
        let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
        let json = try await request("\(r)/contents/\(encoded)?ref=\(ref)") as? [String: Any]
        guard let content = json?["content"] as? String, !content.isEmpty else {
            throw StudioError("Couldn't download \(path) from GitHub.")
        }
        return content.replacingOccurrences(of: "\n", with: "")
    }
}

// Turns a layout from mediakit.js into a US Letter PDF. The HTML is loaded in a
// hidden web view (so the bundled fonts load, as in Safari) and printed with
// iOS's own print system, which also handles page breaks.
@MainActor
final class PDFMaker: NSObject, WKNavigationDelegate {
    struct Margins {
        var top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat
        static let bio = Margins(top: 85, bottom: 72, left: 88.8, right: 88.8)
        static let repertoire = Margins(top: 72, bottom: 64.8, left: 72, right: 72)
    }

    private var loaded: CheckedContinuation<Void, Error>?

    static func letterPDF(html: String, margins: Margins) async throws -> Data {
        try await PDFMaker().make(html: html, margins: margins)
    }

    private func make(html: String, margins: Margins) async throws -> Data {
        let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
        let web = WKWebView(frame: CGRect(x: -20000, y: 0, width: paper.width, height: paper.height))
        web.navigationDelegate = self
        // Printing works most reliably from a web view that is in a window, so it sits far off-screen.
        let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
        window?.addSubview(web)
        defer { web.removeFromSuperview() }
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            loaded = c
            web.loadHTMLString(html, baseURL: Bundle.main.resourceURL) // font files live in the app
        }
        _ = try? await web.callAsyncJavaScript("await document.fonts.ready; return 1", contentWorld: .page)
        try await Task.sleep(nanoseconds: 200_000_000)

        let printable = CGRect(x: margins.left, y: margins.top,
                               width: paper.width - margins.left - margins.right,
                               height: paper.height - margins.top - margins.bottom)
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(web.viewPrintFormatter(), startingAtPageAt: 0)
        renderer.setValue(NSValue(cgRect: paper), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: printable), forKey: "printableRect")
        let data = NSMutableData()
        UIGraphicsBeginPDFContextToData(data, paper, nil)
        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        for page in 0..<max(renderer.numberOfPages, 1) {
            UIGraphicsBeginPDFPage()
            renderer.drawPage(at: page, in: UIGraphicsGetPDFContextBounds())
        }
        UIGraphicsEndPDFContext()
        if renderer.numberOfPages == 0 { throw StudioError("The PDF came out empty. Please try again.") }
        return data as Data
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in loaded?.resume(); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in loaded?.resume(throwing: error); loaded = nil }
    }

    nonisolated func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        Task { @MainActor in loaded?.resume(throwing: error); loaded = nil }
    }
}

// The rebuilt Repertoire List files.
struct RepertoireDraft {
    var docxPath: String
    var pdfPath: String
    var update: RepertoireUpdate
    var pdf: Data

    var changes: [String: FileChange] {
        [docxPath: FileChange(text: nil, base64: update.docx, attachment: true),
         pdfPath: FileChange(text: nil, base64: pdf.base64EncodedString(), attachment: true)]
    }
}

// A biography ready to save: new Word file, new PDF and the relabelled Media Kit page.
struct BioDraft {
    var bio: KitBio
    var update: BioUpdate
    var pdf: Data
    var mediaKitHTML: String?

    var changes: [String: FileChange] {
        var c: [String: FileChange] = [
            bio.docx: FileChange(text: nil, base64: update.docx, attachment: true),
            bio.pdf: FileChange(text: nil, base64: pdf.base64EncodedString(), attachment: true),
        ]
        if let mediaKitHTML { c["media-kit.html"] = FileChange(text: mediaKitHTML, base64: nil, attachment: nil) }
        return c
    }
}
