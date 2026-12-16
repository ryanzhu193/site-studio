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
