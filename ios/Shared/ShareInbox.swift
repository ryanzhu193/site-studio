import Foundation

// The hand-over folder between the Share menu (the share extension) and the app.
// Both live in an "App Group": a small shared folder that iOS lets two parts of
// the same app use. SideStore renames the group when it installs the app (it adds
// your Apple team's code to the end), so the real name is read from the app's
// installation file instead of being typed in here.
enum ShareInbox {
    static let baseGroup = "group.com.ryanzhupiano.sitestudio"
    static let scheme = "sitestudio"

    static var groupID: String? {
        if let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let data = try? Data(contentsOf: url),
           let start = data.range(of: Data("<?xml".utf8)),
           let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
           let plist = try? PropertyListSerialization.propertyList(from: data.subdata(in: start.lowerBound..<end.upperBound), format: nil) as? [String: Any],
           let entitlements = plist["Entitlements"] as? [String: Any],
           let groups = entitlements["com.apple.security.application-groups"] as? [String] {
            return groups.first { $0.hasPrefix(baseGroup) } ?? groups.first
        }
        return baseGroup
    }

    static var folder: URL? {
        guard let id = groupID,
              let root = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) else { return nil }
        let folder = root.appendingPathComponent("Inbox", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    static var isAvailable: Bool { folder != nil }

    private static func stamp() -> String { String(Int(Date().timeIntervalSince1970 * 1000)) }

    /// Copies a shared file into the inbox. Returns false when there is no shared folder.
    @discardableResult
    static func save(fileAt source: URL, name: String? = nil) -> Bool {
        guard let folder else { return false }
        let fileName = (name ?? source.lastPathComponent).replacingOccurrences(of: "/", with: "-")
        let target = folder.appendingPathComponent(stamp() + "-" + fileName)
        do { try FileManager.default.copyItem(at: source, to: target); return true } catch { return false }
    }

    @discardableResult
    static func save(data: Data, name: String) -> Bool {
        guard let folder else { return false }
        let target = folder.appendingPathComponent(stamp() + "-" + name.replacingOccurrences(of: "/", with: "-"))
        return (try? data.write(to: target)) != nil
    }

    /// Saves a web link (for example a YouTube video).
    @discardableResult
    static func save(link: String) -> Bool {
        save(data: Data(link.utf8), name: "link.weblink")
    }

    /// Everything waiting in the inbox, oldest first, moved out so it is only handled once.
    static func take() -> (files: [URL], links: [String]) {
        guard let folder,
              let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path), !names.isEmpty else { return ([], []) }
        var files: [URL] = [], links: [String] = []
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Shared", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        for name in names.sorted() {
            let url = folder.appendingPathComponent(name)
            if name.hasSuffix(".weblink") {
                if let s = try? String(contentsOf: url, encoding: .utf8) { links.append(s) }
                try? FileManager.default.removeItem(at: url)
            } else {
                // Drop the time stamp in front of the original name.
                let original = name.split(separator: "-", maxSplits: 1).last.map(String.init) ?? name
                let target = tmp.appendingPathComponent(original)
                try? FileManager.default.removeItem(at: target)
                if (try? FileManager.default.moveItem(at: url, to: target)) != nil { files.append(target) }
            }
        }
        return (files, links)
    }

    /// The link from sitestudio://share?link=… (used when there is no shared folder).
    static func link(from url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        return URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "link" }?.value
    }

    static func isYouTube(_ link: String) -> Bool {
        link.range(of: #"^https?://(www\.|m\.|music\.)?(youtube\.com|youtu\.be)/"#, options: .regularExpression) != nil
    }
}
