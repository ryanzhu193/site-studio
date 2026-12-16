import UIKit
import SwiftUI
import UniformTypeIdentifiers

// "Site Studio" in the Share menu. It copies the photo, file or link into the
// hand-over folder, then offers to open the app, which picks it up from there.
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareView(model: model, open: { [weak self] in self?.openApp() }, done: { [weak self] in self?.finish() }))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await model.collect(from: extensionContext?.inputItems as? [NSExtensionItem] ?? []) }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    /// Share menus aren't given a way to open apps, so this asks iOS the same way a tapped link would.
    private func openApp() {
        var link = URLComponents()
        link.scheme = ShareInbox.scheme
        link.host = "share"
        if let l = model.linkForURL { link.queryItems = [URLQueryItem(name: "link", value: l)] }
        guard let url = link.url else { finish(); return }
        // Walk up to the app object and call its open-a-link method by name.
        typealias OpenURL = @convention(c) (AnyObject, Selector, NSURL, NSDictionary, AnyObject?) -> Void
        let selector = NSSelectorFromString("openURL:options:completionHandler:")
        var responder: UIResponder? = self
        while let r = responder {
            if r.responds(to: selector), let imp = r.method(for: selector) {
                unsafeBitCast(imp, to: OpenURL.self)(r, selector, url as NSURL, NSDictionary(), nil)
                break
            }
            responder = r.next
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self.finish() }
    }
}

@MainActor
final class ShareModel: ObservableObject {
    enum State { case working, saved(String), failed(String) }
    @Published var state: State = .working
    /// A link to pass in the address itself, when there is no shared folder.
    var linkForURL: String?

    func collect(from items: [NSExtensionItem]) async {
        let providers = items.flatMap { $0.attachments ?? [] }
        for p in providers {
            if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                if let url = await fileURL(p, type: .image) {
                    finish(ShareInbox.save(fileAt: url, name: url.lastPathComponent), what: "the photo")
                    return
                }
                if let data = await data(p, type: .image), let image = UIImage(data: data), let jpeg = image.jpegData(compressionQuality: 0.92) {
                    finish(ShareInbox.save(data: jpeg, name: "Shared-photo.jpg"), what: "the photo")
                    return
                }
            }
            for type in [UTType.pdf, UTType(filenameExtension: "docx") ?? .data, UTType.fileURL] where p.hasItemConformingToTypeIdentifier(type.identifier) {
                if let url = await fileURL(p, type: type == .fileURL ? .data : type) {
                    finish(ShareInbox.save(fileAt: url, name: url.lastPathComponent), what: url.lastPathComponent)
                    return
                }
            }
            if p.hasItemConformingToTypeIdentifier(UTType.url.identifier), let url = await webURL(p) {
                saveLink(url.absoluteString)
                return
            }
            if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier), let text = await string(p),
               let found = Self.firstLink(in: text) {
                saveLink(found)
                return
            }
        }
        state = .failed("Site Studio can use photos, PDF or Word files, and web links such as YouTube videos.")
    }

    private func saveLink(_ link: String) {
        if ShareInbox.save(link: link) { linkForURL = nil } else { linkForURL = link }
        state = .saved(ShareInbox.isYouTube(link) ? "the YouTube video" : "the link")
    }

    private func finish(_ ok: Bool, what: String) {
        state = ok ? .saved(what) : .failed("The file couldn't be handed to Site Studio. In SideStore, refresh Site Studio and try again.")
    }

    static func firstLink(in text: String) -> String? {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        return detector?.firstMatch(in: text, range: range)?.url?.absoluteString
    }

    private func fileURL(_ p: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { c in
            p.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
                // The file is deleted when this returns, so copy it first.
                guard let url else { c.resume(returning: nil); return }
                let copy = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
                try? FileManager.default.removeItem(at: copy)
                c.resume(returning: (try? FileManager.default.copyItem(at: url, to: copy)) != nil ? copy : nil)
            }
        }
    }

    private func data(_ p: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { c in
            p.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in c.resume(returning: data) }
        }
    }

    private func webURL(_ p: NSItemProvider) async -> URL? {
        await withCheckedContinuation { c in
            _ = p.loadObject(ofClass: URL.self) { url, _ in
                c.resume(returning: (url?.scheme?.hasPrefix("http") == true) ? url : nil)
            }
        }
    }

    private func string(_ p: NSItemProvider) async -> String? {
        await withCheckedContinuation { c in
            _ = p.loadObject(ofClass: String.self) { s, _ in c.resume(returning: s) }
        }
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    var open: () -> Void
    var done: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            switch model.state {
            case .working:
                ProgressView("Getting it ready…")
            case .saved(let what):
                Image(systemName: "checkmark.circle.fill").font(.system(size: 48)).foregroundStyle(.green)
                Text("Sent \(what) to Site Studio.").font(.title3).multilineTextAlignment(.center)
                Text("Open Site Studio to choose what it's for. Nothing changes on your website until you save and publish.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(action: open) { Text("Open Site Studio").frame(maxWidth: .infinity) }
                    .buttonStyle(.borderedProminent).tint(Color(red: 0.23, green: 0.19, blue: 0.16))
                Button("Done", action: done)
            case .failed(let why):
                Image(systemName: "exclamationmark.triangle").font(.system(size: 44)).foregroundStyle(.orange)
                Text(why).multilineTextAlignment(.center)
                Button("Close", action: done)
            }
            Spacer()
        }
        .padding(28)
    }
}
