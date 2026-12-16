import Foundation
import SwiftUI
import UIKit

// The app's state and the steps of a change: read the site, understand the
// request, fill in the form, preview, save as a proposed change, publish.
@MainActor
final class Studio: ObservableObject {
    let settings: AppSettings
    private var engine: Engine?

    @Published var site: SiteSnapshot?
    @Published var summary: SiteSummary?
    @Published var loadingStatus: String?
    @Published var errorMessage: String?
    @Published var pending: [PullRequest] = []
    /// "Bigger changes" switch: send this request to Google Gemini instead of the on-device AI.
    @Published var useGeminiNow = false

    init(settings: AppSettings) {
        self.settings = settings
        do { engine = try Engine() } catch { errorMessage = error.localizedDescription }
    }

    var today: String { Date().isoDay }

    // MARK: Which AI to use

    var interpreter: Interpreter {
        let gemini = GeminiInterpreter(apiKey: settings.geminiKey, preferredModel: settings.geminiModel) { [weak settings] model in
            Task { @MainActor in if settings?.geminiModel.isEmpty == true { settings?.geminiModel = model } }
        }
        if useGeminiNow && hasGeminiKey { return gemini }
        switch settings.engine {
        case .formsOnly:
            return NoInterpreter()
        case .gemini:
            return settings.geminiKey.isEmpty ? NoInterpreter() : gemini
        case .local:
            return localReady ? LocalInterpreter() : NoInterpreter()
        case .apple, .automatic:
            #if canImport(FoundationModels)
            if #available(iOS 26.0, *), AppleAI.isAvailable { return AppleInterpreter() }
            #endif
            if settings.engine == .automatic && localReady { return LocalInterpreter() }
            return NoInterpreter()
        }
    }

    var localReady: Bool { LocalModelInfo.isBuiltIn && LocalModelInfo.isDownloaded }

    var hasGeminiKey: Bool { !settings.geminiKey.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Show the Gemini switch when a key is set and the usual AI is something else.
    var offersGeminiSwitch: Bool { hasGeminiKey && settings.engine != .gemini }

    var canDescribe: Bool { !(interpreter is NoInterpreter) }

    // MARK: Reading the site

    func loadSite(force: Bool = false) async {
        guard settings.hasGitHub else { return }
        if site != nil && !force { return }
        loadingStatus = "Reading your website"
        defer { loadingStatus = nil }
        do {
            let snapshot = try await settings.github.loadSite { [weak self] done, total in
                Task { @MainActor in self?.loadingStatus = "Reading your website (\(done) of \(total) files)" }
            }
            site = snapshot
            summary = try engine?.summarize(snapshot.text)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Understanding a request

    func interpret(_ request: String, attachments: [Attachment]) async throws -> ActionDraft {
        await loadSite(force: true)
        guard let site, let engine else { throw StudioError(errorMessage ?? "Couldn't read your website.") }
        let brief = try engine.brief(site.text, today: today)
        var draft = try await interpreter.interpret(request: request, brief: brief, today: Date().longDay, attachments: attachments)
        if draft.kind == "unsupported" || ActionKind(rawValue: draft.kind) == nil {
            throw StudioError(draft.note.isEmpty ? "The app can't make that kind of change yet. Try the web version of Site Studio for anything unusual." : draft.note)
        }
        // A date the AI wrote loosely ("14 March 2027") becomes 2027-03-14.
        if !draft.date.isEmpty { draft.date = engine.isoDate(draft.date) }
        if draft.file.isEmpty, let first = attachments.first { draft.file = first.name }
        // Text changes: let the AI write the new wording for just that one piece.
        if draft.kind == ActionKind.editText.rawValue, let block = summary?.textBlocks.first(where: { $0.id == draft.target }) {
            let instruction = draft.instruction.isEmpty ? request : draft.instruction
            draft.text = (try? await interpreter.rewrite(text: block.inner, instruction: instruction)) ?? block.inner
        }
        return draft
    }

    func isoDate(_ text: String) -> String { engine?.isoDate(text) ?? "" }

    func rewrite(_ text: String, instruction: String) async throws -> String {
        try await interpreter.rewrite(text: text, instruction: instruction)
    }

    // MARK: Turning a form into changes

    func apply(_ draft: ActionDraft, attachments: [Attachment]) throws -> ApplyResult {
        guard let site, let engine else { throw StudioError("Your website hasn't been read yet.") }
        return try engine.apply(site.text, action: draft, attachments: attachments, today: today)
    }

    func previewHTML(page: String, result: ApplyResult, attachments: [Attachment], showNew: Bool) -> String {
        guard let site, let engine else { return "" }
        var files = site.text
        if showNew { for (path, change) in result.changes { if let t = change.text { files[path] = t } } }
        return (try? engine.preview(page: page, files: files, attachments: showNew ? attachments : [], assetBase: site.rawBase, original: showNew ? site.text[page] : nil)) ?? ""
    }

    func diffHTML(result: ApplyResult) -> String {
        guard let site, let engine else { return "" }
        return (try? engine.diff(files: site.text, changes: result.changes)) ?? ""
    }

    // MARK: Site check

    func checkSite() -> [CheckItem] {
        guard let site, let engine else { return [] }
        return (try? engine.check(site.text, paths: Array(site.allPaths), today: today)) ?? []
    }

    func fixSite(_ fixes: [(id: String, text: String)]) throws -> ApplyResult {
        guard let site, let engine else { throw StudioError("Your website hasn't been read yet.") }
        return try engine.fix(site.text, fixes: fixes, today: today)
    }

    /// Serious problems a change would add (checked before saving or publishing).
    func newProblems(_ result: ApplyResult) -> [String] {
        guard let site, let engine else { return [] }
        var after = site.text
        var paths = site.allPaths
        for (p, c) in result.changes {
            paths.insert(p)
            if let t = c.text { after[p] = t }
        }
        let before = Set(((try? engine.check(site.text, paths: Array(site.allPaths), today: today)) ?? []).filter { $0.level == "problem" }.map(\.message))
        let now = ((try? engine.check(after, paths: Array(paths), today: today)) ?? []).filter { $0.level == "problem" }
        return now.filter { !before.contains($0.message) }.map { $0.page.isEmpty ? $0.message : "\(pageName($0.page)): \($0.message)" }
    }

    var finishedConcerts: CheckItem? { checkSite().first { $0.fix == "movePast" } }

    /// Tries each outside link (videos, social pages, the booking form's address) without submitting anything.
    func checkOutsideLinks() async -> [CheckItem] {
        guard let site, let engine, let links = try? engine.outsideLinks(site.text) else { return [] }
        var items: [CheckItem] = []
        await withTaskGroup(of: CheckItem?.self) { group in
            for link in links {
                group.addTask { await Studio.probe(link) }
            }
            for await item in group { if let item { items.append(item) } }
        }
        return items.sorted { $0.message < $1.message }
    }

    nonisolated private static func probe(_ link: OutsideLink) async -> CheckItem? {
        let page = link.pages.first ?? ""
        func item(_ level: String, _ msg: String) -> CheckItem {
            CheckItem(level: level, area: "Outside links", message: msg, page: page, fix: "", safe: false, needsText: false)
        }
        var target = link.url
        if !link.youtubeId.isEmpty {
            // YouTube says whether a video still exists through its public "oEmbed" address.
            target = "https://www.youtube.com/oembed?format=json&url=https://www.youtube.com/watch?v=\(link.youtubeId)"
        }
        guard let url = URL(string: target) else { return nil }
        var req = URLRequest(url: url, timeoutInterval: 12)
        req.httpMethod = "GET" // never POST: the booking form is only looked at, not sent
        req.setValue("Mozilla/5.0 (iPhone) SiteStudio", forHTTPHeaderField: "User-Agent")
        do {
            let (_, response) = try await URLSession.shared.data(for: req)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 200..<400: return nil
            case 404, 410:
                if !link.youtubeId.isEmpty { return item("problem", "A video on the Recordings page is no longer on YouTube (\(link.youtubeId)).") }
                if link.form { return item("problem", "The booking form's Formspree address doesn't exist any more, so inquiries won't arrive.") }
                return item("problem", "This link leads to a page that doesn't exist: \(link.url)")
            case 401, 403:
                if !link.youtubeId.isEmpty { return item("warning", "A video (\(link.youtubeId)) may be private or blocked from other websites.") }
                return nil // many sites (Instagram, Facebook) refuse automatic checks; that's not a broken link
            default:
                return nil
            }
        } catch {
            return item("warning", "Couldn't reach \(link.url). It may be down, or your connection dropped.")
        }
    }

    // MARK: Saving and publishing

    func propose(_ draft: ActionDraft, result: ApplyResult, request: String, status: @escaping (String) -> Void) async throws -> PullRequest {
        guard let site else { throw StudioError("Your website hasn't been read yet.") }
        let kind = ActionKind(rawValue: draft.kind)?.label ?? "Change"
        let title = result.summary.isEmpty ? kind : String(result.summary.prefix(90))
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let slug = kind.lowercased().replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
        var body = "**Made in the Site Studio app** (\(interpreter.name)).\n\n**What changes:** \(result.summary)\n"
        if !request.isEmpty { body += "\n**Ryan's request:**\n\n> \(request.replacingOccurrences(of: "\n", with: "\n> "))\n" }
        body += "\nFiles: \(result.changes.keys.sorted().joined(separator: ", "))"
        let pr = try await settings.github.propose(site: site, changes: result.changes, title: title, body: body, branchName: "studio/\(stamp.string(from: Date()))-\(slug)", status: status)
        await refreshPending()
        return pr
    }

    /// Saves any set of file changes as a proposed change (pull request) on a new branch.
    func proposeChanges(_ changes: [String: FileChange], title: String, body: String, slug: String, status: @escaping (String) -> Void) async throws -> PullRequest {
        guard let site else { throw StudioError("Your website hasn't been read yet.") }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let pr = try await settings.github.propose(site: site, changes: changes, title: title, body: body, branchName: "studio/\(stamp.string(from: Date()))-\(slug)", status: status)
        await refreshPending()
        return pr
    }

    // MARK: Media kit biographies

    /// The biographies listed on the Media Kit page.
    var kitBios: [KitBio] {
        guard let html = site?.text["media-kit.html"] else { return [] }
        return (try? engine?.kitBios(html)) ?? []
    }

    /// Downloads a biography's Word file and reads its paragraphs.
    func loadBio(_ bio: KitBio) async throws -> (docx: String, text: BioText) {
        guard let site, let engine else { throw StudioError("Your website hasn't been read yet.") }
        let docx = try await settings.github.fileBase64(bio.docx, ref: site.sha)
        return (docx, try engine.readBio(docx: docx))
    }

    func countWords(_ paragraphs: [String]) -> Int { engine?.countWords(paragraphs) ?? 0 }

    /// Builds the new Word file, PDF and Media Kit label for an edited biography.
    func makeBioDraft(_ bio: KitBio, docx: String, paragraphs: [String]) async throws -> BioDraft {
        guard let engine else { throw StudioError("The editing engine isn't running.") }
        let update = try engine.updateBio(docx: docx, paragraphs: paragraphs)
        let pdf = try await PDFMaker.letterPDF(html: update.pdfHtml, margins: .bio)
        var kit: String?
        if let html = site?.text["media-kit.html"] {
            let relabelled = try engine.relabelKit(html, docx: bio.docx, words: update.words)
            if relabelled != html { kit = relabelled }
        }
        return BioDraft(bio: bio, update: update, pdf: pdf, mediaKitHTML: kit)
    }

    /// The Repertoire List files on the Media Kit page, if there are any.
    var repertoireKit: KitFile? {
        guard let html = site?.text["media-kit.html"] else { return nil }
        return engine?.kitRepertoire(html)
    }

    /// Rebuilds the Repertoire List Word file and PDF from a version of the Repertoire page.
    func rebuildRepertoire(page: String) async throws -> RepertoireDraft {
        guard let site, let engine else { throw StudioError("Your website hasn't been read yet.") }
        guard let kit = repertoireKit else { throw StudioError("The Media Kit page doesn't link a repertoire list Word file and PDF.") }
        let docx = try await settings.github.fileBase64(kit.docx, ref: site.sha)
        let update = try engine.updateRepertoire(docx: docx, page: page)
        let pdf = try await PDFMaker.letterPDF(html: update.pdfHtml, margins: .repertoire)
        return RepertoireDraft(docxPath: kit.docx, pdfPath: kit.pdf, update: update, pdf: pdf)
    }

    /// The Repertoire page as editable lists.
    func repertoireSections() throws -> [RepSection] {
        guard let page = site?.text["repertoire.html"], let engine else { throw StudioError("The Repertoire page wasn't found.") }
        return try engine.parseRepertoire(page)
    }

    /// A change to the Repertoire page from edited lists, ready to preview like any other change.
    func repertoireResult(_ sections: [RepSection]) throws -> ApplyResult {
        guard let page = site?.text["repertoire.html"], let engine else { throw StudioError("The Repertoire page wasn't found.") }
        let next = try engine.writeRepertoirePage(page, sections: sections)
        guard next != page else { throw StudioError("Nothing has changed yet.") }
        return ApplyResult(changes: ["repertoire.html": FileChange(text: next, base64: nil, attachment: nil)],
                           summary: "Update the repertoire list.", errors: [], notes: [], pages: ["repertoire.html"])
    }

    /// Where a new composer goes: in surname order when the list is already in that order, otherwise at the end.
    func insertComposer(_ composer: RepComposer, into list: inout [RepComposer]) {
        guard let engine, engine.surnameSorted(list) else { list.append(composer); return }
        let key = engine.surname(composer.name)
        let index = list.firstIndex { engine.surname($0.name) > key } ?? list.count
        list.insert(composer, at: index)
    }

    func proposeRepertoire(_ draft: RepertoireDraft, status: @escaping (String) -> Void) async throws -> PullRequest {
        let body = "**Made in the Site Studio app.**\n\n**What changes:** the Repertoire List PDF and Word file were rebuilt from the Repertoire page (\(draft.update.composers) composers, \(draft.update.works) works), in the existing layout.\n\nFiles: \(draft.changes.keys.sorted().joined(separator: ", "))"
        return try await proposeChanges(draft.changes, title: "Rebuild the repertoire list PDF and Word file", body: body, slug: "repertoire-list", status: status)
    }

    func proposeBio(_ draft: BioDraft, status: @escaping (String) -> Void) async throws -> PullRequest {
        let name = draft.bio.label.replacingOccurrences(of: #"\s*\(\d+ words\)"#, with: "", options: .regularExpression)
        let title = "Update the \(name.lowercased()) in the media kit (\(draft.update.words) words)"
        var body = "**Made in the Site Studio app.**\n\n**What changes:** the \(name.lowercased()) was edited. "
        body += "Its Word file and PDF were rebuilt in the existing layout (\(draft.update.oldWords) words before, \(draft.update.words) now)"
        body += draft.mediaKitHTML == nil ? ".\n" : ", and the word count on the Media Kit page was updated.\n"
        body += "\nFiles: \(draft.changes.keys.sorted().joined(separator: ", "))"
        return try await proposeChanges(draft.changes, title: title, body: body, slug: "media-kit-bio", status: status)
    }

    func publish(_ pr: PullRequest) async throws {
        try await settings.github.publish(pr)
        self.site = nil // read the site again next time
        await refreshPending()
    }

    func discard(_ pr: PullRequest) async throws {
        try await settings.github.discard(pr)
        await refreshPending()
    }

    func refreshPending() async {
        guard settings.hasGitHub else { pending = []; return }
        pending = (try? await settings.github.openPullRequests()) ?? pending
    }

    // MARK: Attachments

    func uniqueName(_ name: String) -> String {
        let taken = site?.allPaths ?? []
        let ext = (name as NSString).pathExtension
        let base = (name as NSString).deletingPathExtension
        var candidate = name
        var n = 2
        while taken.contains(candidate) {
            candidate = ext.isEmpty ? "\(base)-\(n)" : "\(base)-\(n).\(ext)"
            n += 1
        }
        return candidate
    }

    func photoAttachment(from data: Data, suggestedName: String) -> Attachment? {
        guard let image = UIImage(data: data) else { return nil }
        // Photos are resized to at most 2400 pixels so the website stays fast.
        let maxSide: CGFloat = 2400
        let scale = min(1, maxSide / max(image.size.width, image.size.height))
        let size = CGSize(width: (image.size.width * scale).rounded(), height: (image.size.height * scale).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        guard let jpeg = resized.jpegData(compressionQuality: 0.86) else { return nil }
        return Attachment(name: uniqueName(Self.cleanName(suggestedName, ext: "jpg")), mime: "image/jpeg", base64: jpeg.base64EncodedString(), width: Int(size.width), height: Int(size.height))
    }

    func fileAttachment(from url: URL) -> Attachment? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        let ext = url.pathExtension.lowercased()
        let mime = ext == "pdf" ? "application/pdf" : ext == "docx" ? "application/vnd.openxmlformats-officedocument.wordprocessingml.document" : "application/octet-stream"
        return Attachment(name: uniqueName(Self.cleanName(url.lastPathComponent, ext: ext)), mime: mime, base64: data.base64EncodedString(), width: nil, height: nil)
    }

    static func cleanName(_ name: String, ext: String) -> String {
        var base = (name as NSString).deletingPathExtension.folding(options: .diacriticInsensitive, locale: .current)
        base = base.replacingOccurrences(of: "[^A-Za-z0-9]+", with: "-", options: .regularExpression).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        if base.isEmpty { base = "file" }
        return ext.isEmpty ? base : "\(base).\(ext)"
    }
}
