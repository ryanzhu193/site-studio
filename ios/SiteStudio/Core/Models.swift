import Foundation

// One change to the website, in a form both the AI and the forms can fill in.
// The editing engine (engine.js) turns it into exact file changes.
struct ActionDraft: Codable, Hashable {
    var kind: String = ""
    var target: String = ""
    var date: String = ""
    var city: String = ""
    var venue: String = ""
    var programme: [String] = []
    var ensemble: String = ""
    var ticketsUrl: String = ""
    var url: String = ""
    var title: String = ""
    var subtitle: String = ""
    var text: String = ""
    var instruction: String = ""
    var file: String = ""
    var alt: String = ""
    var group: String = ""
    var label: String = ""
    var note: String = ""

    init() {}

    // Missing fields simply stay empty.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func str(_ k: CodingKeys) -> String { (try? c.decodeIfPresent(String.self, forKey: k)) ?? "" }
        kind = str(.kind); target = str(.target); date = str(.date); city = str(.city); venue = str(.venue)
        programme = (try? c.decodeIfPresent([String].self, forKey: .programme)) ?? []
        ensemble = str(.ensemble); ticketsUrl = str(.ticketsUrl); url = str(.url); title = str(.title)
        subtitle = str(.subtitle); text = str(.text); instruction = str(.instruction); file = str(.file)
        alt = str(.alt); group = str(.group); label = str(.label); note = str(.note)
    }
}

enum ActionKind: String, CaseIterable, Identifiable {
    case addPerformance, editPerformance, removePerformance, movePastPerformances
    case addRecording, removeRecording
    case editText, replacePhoto
    case addDocument, updateDocument

    var id: String { rawValue }

    var label: String {
        switch self {
        case .addPerformance: return "Add a concert"
        case .editPerformance: return "Change a concert"
        case .removePerformance: return "Remove a concert"
        case .movePastPerformances: return "Move finished concerts to Past"
        case .addRecording: return "Add a video"
        case .removeRecording: return "Remove a video"
        case .editText: return "Change some text"
        case .replacePhoto: return "Replace a photo"
        case .addDocument: return "Add a Media Kit download"
        case .updateDocument: return "Replace a Media Kit file"
        }
    }

    var symbol: String {
        switch self {
        case .addPerformance: return "calendar.badge.plus"
        case .editPerformance: return "calendar"
        case .removePerformance: return "calendar.badge.minus"
        case .movePastPerformances: return "clock.arrow.circlepath"
        case .addRecording: return "play.rectangle"
        case .removeRecording: return "play.slash"
        case .editText: return "text.alignleft"
        case .replacePhoto: return "photo"
        case .addDocument: return "doc.badge.plus"
        case .updateDocument: return "doc.badge.arrow.up"
        }
    }
}

// What the engine reads from the site.
struct Performance: Codable, Identifiable, Hashable {
    var id: String
    var list: String
    var date: String
    var city: String
    var venue: String
    var programme: [String]
    var ensemble: String
    var ticketsUrl: String
}

struct Recording: Codable, Identifiable, Hashable {
    var id: String
    var youtubeId: String
    var title: String
    var subtitle: String
}

struct TextBlock: Codable, Identifiable, Hashable {
    var id: String
    var page: String
    var tag: String
    var text: String
    var inner: String
}

struct SitePhoto: Codable, Identifiable, Hashable {
    var id: String
    var page: String
    var src: String
    var alt: String
}

struct DocFile: Codable, Hashable {
    var file: String
    var label: String
}

struct SiteDocument: Codable, Identifiable, Hashable {
    var id: String
    var group: String
    var label: String
    var files: [DocFile]
}

struct PerformanceLists: Codable {
    var upcoming: [Performance]
    var past: [Performance]
}

struct SiteSummary: Codable {
    var performances: PerformanceLists?
    var recordings: [Recording]
    var textBlocks: [TextBlock]
    var photos: [SitePhoto]
    var documents: [SiteDocument]
    var documentGroups: [String]
    var pages: [String]
}

struct FileChange: Codable {
    var text: String?
    var base64: String?
    var attachment: Bool?
}

struct ApplyResult: Codable {
    var changes: [String: FileChange]
    var summary: String
    var errors: [String]
    var notes: [String]
    var pages: [String]
}

// A photo or file Ryan attached, ready to upload.
struct Attachment: Codable, Identifiable, Hashable {
    var id: String { name }
    var name: String
    var mime: String
    var base64: String
    var width: Int?
    var height: Int?
    var isPhoto: Bool { mime.hasPrefix("image/") }
}

// The website as it is on GitHub right now.
struct SiteSnapshot {
    var branch: String
    var sha: String
    var text: [String: String]
    var allPaths: Set<String>
    var liveURL: URL
    var rawBase: String
}

struct PullRequest: Identifiable, Hashable {
    var id: Int { number }
    var number: Int
    var title: String
    var url: URL
    var branch: String
    var created: Date?
}

struct StudioError: LocalizedError {
    var message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func pageName(_ file: String) -> String {
    if file == "index.html" { return "Home" }
    return file.replacingOccurrences(of: ".html", with: "")
        .replacingOccurrences(of: "-", with: " ")
        .capitalized
}

// One result of "Check my site".
struct CheckItem: Codable, Identifiable, Hashable {
    var id: String { "\(level)|\(page)|\(message)" }
    var level: String // problem, warning, ok
    var area: String
    var message: String
    var page: String
    var fix: String
    var safe: Bool
    var needsText: Bool
}

struct OutsideLink: Codable, Hashable {
    var url: String
    var pages: [String]
    var youtubeId: String
    var form: Bool
}

// Media kit biographies (mediakit.js).
struct KitBio: Codable, Hashable, Identifiable {
    var id: String { docx }
    var label: String
    var docx: String
    var pdf: String
}

struct BioText: Codable {
    var title: String
    var paragraphs: [String]
}

struct BioUpdate: Codable {
    var title: String
    var words: Int
    var oldWords: Int
    var docx: String
    var pdfHtml: String
}

struct KitFile: Codable, Hashable {
    var label: String
    var docx: String
    var pdf: String
}

struct RepertoireUpdate: Codable {
    var sections: Int
    var composers: Int
    var works: Int
    var docx: String
    var pdfHtml: String
}

// The Repertoire page as lists (mediakit.js parseRepertoire / writeRepertoirePage).
struct RepSub: Codable, Identifiable, Hashable {
    var id = UUID()
    var text: String
    var book: Bool
    enum CodingKeys: String, CodingKey { case text, book }
}

struct RepWork: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var subs: [RepSub]
    enum CodingKeys: String, CodingKey { case title, subs }
}

struct RepComposer: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var works: [RepWork]
    enum CodingKeys: String, CodingKey { case name, works }
}

struct RepSection: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var composers: [RepComposer]
    enum CodingKeys: String, CodingKey { case name, composers }
}
