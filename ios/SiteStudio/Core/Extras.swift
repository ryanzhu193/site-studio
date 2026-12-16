import Foundation
import UIKit
import UserNotifications

// MARK: - SideStore refresh reminder

// Apps installed with a free Apple account stop opening 7 days after their last refresh.
// The date is written inside the app, in a file called embedded.mobileprovision.
enum AppExpiry {
    static var date: Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plistData = data.subdata(in: start.lowerBound..<end.upperBound)
        let plist = try? PropertyListSerialization.propertyList(from: plistData, format: nil) as? [String: Any]
        return plist?["ExpirationDate"] as? Date
    }

    /// Asks once for permission, then sets a reminder a day before the app stops opening.
    static func scheduleReminder() async {
        guard let expiry = date else { return }
        let center = UNUserNotificationCenter.current()
        let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        guard granted else { return }
        center.removePendingNotificationRequests(withIdentifiers: ["sidestore-refresh"])
        var when = expiry.addingTimeInterval(-24 * 3600)
        if when < Date().addingTimeInterval(60) { when = Date().addingTimeInterval(60) }
        guard when < expiry else { return }
        let content = UNMutableNotificationContent()
        content.title = "Refresh Site Studio in SideStore"
        content.body = "It stops opening \(expiry.formatted(date: .abbreviated, time: .shortened)). Open SideStore and tap Refresh All."
        content.sound = .default
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: when)
        let request = UNNotificationRequest(identifier: "sidestore-refresh", content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
        try? await center.add(request)
    }
}

// MARK: - Backup

extension GitHub {
    /// Downloads the whole website as one .zip file, ready to save in Files or iCloud Drive.
    func backup() async throws -> URL {
        guard let url = URL(string: "https://api.github.com\(r)/zipball") else { throw StudioError("Bad GitHub address.") }
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.setValue("Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (tmp, response) = try await URLSession.shared.download(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else { throw StudioError("GitHub couldn't make the backup (error \(status)). Try again in a minute.") }
        let name = repo.split(separator: "/").last.map(String.init) ?? "website"
        let target = FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-backup-\(Date().isoDay).zip")
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.moveItem(at: tmp, to: target)
        return target
    }
}

// MARK: - Things shared to the app

// A photo or file opened in Site Studio from another app (Files, Mail, Safari downloads…).
@MainActor
final class Inbox: ObservableObject {
    @Published var attachment: Attachment?
    /// A web link shared from the Share menu (for example a YouTube video).
    @Published var link: String?

    /// Picks up anything sent from the Share menu.
    func collectShared(studio: Studio, from url: URL? = nil) {
        if let url, let l = ShareInbox.link(from: url) { link = l }
        let (files, links) = ShareInbox.take()
        if let last = links.last { link = last }
        if let file = files.last { receive(file, studio: studio) }
    }

    func receive(_ url: URL, studio: Studio) {
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "heic", "heif", "webp"].contains(ext) {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let data = try? Data(contentsOf: url) {
                attachment = studio.photoAttachment(from: data, suggestedName: url.deletingPathExtension().lastPathComponent)
            }
        } else {
            attachment = studio.fileAttachment(from: url)
        }
    }
}

enum Clipboard {
    /// The YouTube link on the clipboard, if any. Reading it shows iPhone's "Allow Paste" question.
    static func youTubeLink() -> String? {
        guard let s = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
              s.range(of: #"^https?://(www\.|m\.)?(youtube\.com|youtu\.be)/"#, options: .regularExpression) != nil else { return nil }
        return s
    }
}
