import Foundation
import JavaScriptCore

// Runs engine.js (the tested editing code) with Apple's built-in JavaScriptCore.
final class Engine {
    private let context: JSContext
    private var lastError: String?

    init() throws {
        guard let context = JSContext() else { throw StudioError("Could not start the editing engine.") }
        self.context = context
        guard let url = Bundle.main.url(forResource: "engine", withExtension: "js"),
              let source = try? String(contentsOf: url, encoding: .utf8) else {
            throw StudioError("The editing engine is missing from the app.")
        }
        context.exceptionHandler = { [weak self] _, exception in
            self?.lastError = exception?.toString()
        }
        context.evaluateScript(source)
        if let kitURL = Bundle.main.url(forResource: "mediakit", withExtension: "js"),
           let kit = try? String(contentsOf: kitURL, encoding: .utf8) {
            context.evaluateScript(kit)
        }
        if let lastError { throw StudioError("The editing engine failed to load: \(lastError)") }
    }

    /// Calls SiteEngine.<function>(...args) with JSON arguments and returns the JSON result.
    private func call(_ function: String, _ args: [Any], in object: String = "SiteEngine") throws -> Data {
        lastError = nil
        var names: [String] = []
        for (i, arg) in args.enumerated() {
            let data = try JSONSerialization.data(withJSONObject: arg, options: [.fragmentsAllowed])
            let name = "__arg\(i)"
            context.setObject(String(data: data, encoding: .utf8), forKeyedSubscript: name as NSString)
            names.append("JSON.parse(\(name))")
        }
        let script = "JSON.stringify(\(object).\(function)(\(names.joined(separator: ","))))"
        let value = context.evaluateScript(script)
        if let lastError { throw StudioError("The editing engine hit a problem: \(lastError)") }
        guard let string = value?.toString(), let data = string.data(using: .utf8) else {
            throw StudioError("The editing engine returned nothing.")
        }
        return data
    }

    func summarize(_ files: [String: String]) throws -> SiteSummary {
        try JSONDecoder().decode(SiteSummary.self, from: call("summarize", [files]))
    }

    func brief(_ files: [String: String], today: String) throws -> String {
        try JSONDecoder().decode(String.self, from: call("brief", [files, today]))
    }

    func apply(_ files: [String: String], action: ActionDraft, attachments: [Attachment], today: String) throws -> ApplyResult {
        let actionJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(action))
        let attJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(attachments))
        let options: [String: Any] = ["attachments": attJSON, "today": today]
        return try JSONDecoder().decode(ApplyResult.self, from: call("apply", [files, actionJSON, options]))
    }

    func preview(page: String, files: [String: String], attachments: [Attachment], assetBase: String, original: String?) throws -> String {
        let attJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(attachments))
        return try JSONDecoder().decode(String.self, from: call("preview", [page, files, attJSON, assetBase, original ?? NSNull()]))
    }

    func diff(files: [String: String], changes: [String: FileChange]) throws -> String {
        let changesJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(changes))
        return try JSONDecoder().decode(String.self, from: call("diff", [files, changesJSON]))
    }

    func check(_ files: [String: String], paths: [String], today: String) throws -> [CheckItem] {
        try JSONDecoder().decode([CheckItem].self, from: call("check", [files, paths, today]))
    }

    /// fixes: ids from CheckItem.fix, with typed text for the ones that need it.
    func fix(_ files: [String: String], fixes: [(id: String, text: String)], today: String) throws -> ApplyResult {
        let list: [[String: String]] = fixes.map { ["id": $0.id, "text": $0.text] }
        return try JSONDecoder().decode(ApplyResult.self, from: call("fix", [files, list, ["today": today]]))
    }

    func outsideLinks(_ files: [String: String]) throws -> [OutsideLink] {
        try JSONDecoder().decode([OutsideLink].self, from: call("outsideLinks", [files]))
    }

    func isoDate(_ text: String) -> String {
        (try? JSONDecoder().decode(String.self, from: call("parseDate", [text]))) ?? ""
    }
}

extension Date {
    var isoDay: String {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: self)
    }

    var longDay: String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEEE d MMMM yyyy"
        return f.string(from: self)
    }
}

// MARK: Media kit (mediakit.js)

extension Engine {

    func kitBios(_ mediaKitHTML: String) throws -> [KitBio] {
        try JSONDecoder().decode([KitBio].self, from: call("kitBios", [mediaKitHTML], in: "MediaKit"))
    }

    func readBio(docx base64: String) throws -> BioText {
        try JSONDecoder().decode(BioText.self, from: call("readBio", [base64], in: "MediaKit"))
    }

    func updateBio(docx base64: String, paragraphs: [String]) throws -> BioUpdate {
        try JSONDecoder().decode(BioUpdate.self, from: call("updateBio", [base64, paragraphs], in: "MediaKit"))
    }

    func countWords(_ paragraphs: [String]) -> Int {
        (try? JSONDecoder().decode(Int.self, from: call("countWords", [paragraphs], in: "MediaKit"))) ?? 0
    }

    func relabelKit(_ html: String, docx: String, words: Int) throws -> String {
        try JSONDecoder().decode(String.self, from: call("relabelKit", [html, docx, words], in: "MediaKit"))
    }

    func kitRepertoire(_ mediaKitHTML: String) -> KitFile? {
        try? JSONDecoder().decode(KitFile?.self, from: call("kitRepertoire", [mediaKitHTML], in: "MediaKit"))
    }

    func updateRepertoire(docx base64: String, page: String) throws -> RepertoireUpdate {
        try JSONDecoder().decode(RepertoireUpdate.self, from: call("updateRepertoire", [base64, page], in: "MediaKit"))
    }

    func parseRepertoire(_ page: String) throws -> [RepSection] {
        try JSONDecoder().decode([RepSection].self, from: call("parseRepertoire", [page], in: "MediaKit"))
    }

    func writeRepertoirePage(_ page: String, sections: [RepSection]) throws -> String {
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(sections))
        return try JSONDecoder().decode(String.self, from: call("writeRepertoirePage", [page, json], in: "MediaKit"))
    }

    func surnameSorted(_ composers: [RepComposer]) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(composers)) else { return false }
        return (try? JSONDecoder().decode(Bool.self, from: call("isSortedBySurname", [json], in: "MediaKit"))) ?? false
    }

    func surname(_ name: String) -> String {
        (try? JSONDecoder().decode(String.self, from: call("surname", [name], in: "MediaKit"))) ?? name.lowercased()
    }
}
