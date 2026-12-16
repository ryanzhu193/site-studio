import Foundation
import UIKit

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

// Turns the biography layout (HTML from mediakit.js) into a US Letter PDF,
// using the same printing system as the Print button in Safari.
enum PDFMaker {
    struct Margins { var top: CGFloat = 85, bottom: CGFloat = 72, left: CGFloat = 88.8, right: CGFloat = 88.8 }

    @MainActor
    static func letterPDF(html: String, margins: Margins = Margins()) -> Data {
        let paper = CGRect(x: 0, y: 0, width: 612, height: 792)
        let printable = CGRect(x: margins.left, y: margins.top,
                               width: paper.width - margins.left - margins.right,
                               height: paper.height - margins.top - margins.bottom)
        let renderer = UIPrintPageRenderer()
        renderer.addPrintFormatter(UIMarkupTextPrintFormatter(markupText: html), startingAtPageAt: 0)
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
        return data as Data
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
