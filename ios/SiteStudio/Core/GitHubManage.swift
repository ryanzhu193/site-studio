import Foundation

// The "Website" tab's GitHub jobs: what's live, what's waiting, past changes (with Undo),
// and tidying up old branches. Nothing here writes to the main branch directly:
// an Undo is a new proposed change, like any other.

struct SiteCommit: Identifiable, Hashable {
    var id: String { sha }
    var sha: String
    var message: String
    var date: Date?
    var author: String
    var url: URL?
    var title: String { message.components(separatedBy: "\n").first ?? message }
}

struct PagesStatus {
    enum State { case live, building, failed, unknown }
    var state: State
    var date: Date?
    var detail: String
}

struct BranchInfo: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var finished: Bool // everything on it is already on the main branch
    var hasOpenChange: Bool
}

struct ChangedFile: Identifiable, Hashable {
    var id: String { path }
    var path: String
    var status: String // added, modified, removed, renamed
}

struct PullDetail {
    var pr: PullRequest
    var body: String
    var author: String
    var files: [ChangedFile]
    var headSha: String
    var mergeable: Bool?
}

extension GitHub {
    /// Like request(), but hands back the status instead of throwing on 403/404.
    func peek(_ path: String) async -> (Int, Any?) {
        guard let url = URL(string: "https://api.github.com" + path) else { return (0, nil) }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        guard let (data, response) = try? await URLSession.shared.data(for: req) else { return (0, nil) }
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, try? JSONSerialization.jsonObject(with: data))
    }

    private static func date(_ s: Any?) -> Date? { ISO8601DateFormatter().date(from: s as? String ?? "") }

    // MARK: Live site

    /// The latest GitHub Pages publish. Needs the token's "Pages: Read-only" permission.
    func pagesStatus() async -> PagesStatus? {
        let (status, json) = await peek("\(r)/pages/builds/latest")
        guard status == 200, let b = json as? [String: Any] else { return nil }
        let when = Self.date(b["updated_at"]) ?? Self.date(b["created_at"])
        switch b["status"] as? String ?? "" {
        case "built": return PagesStatus(state: .live, date: when, detail: "The website is up to date.")
        case "building", "queued": return PagesStatus(state: .building, date: when, detail: "GitHub is publishing the latest change. It's usually live within two minutes.")
        case "errored":
            let msg = (b["error"] as? [String: Any])?["message"] as? String ?? ""
            return PagesStatus(state: .failed, date: when, detail: "The last publish failed. The previous version is still live. " + msg)
        default: return PagesStatus(state: .unknown, date: when, detail: "GitHub didn't say.")
        }
    }

    // MARK: History and Undo

    func history(limit: Int = 25) async throws -> [SiteCommit] {
        let list = try await request("\(r)/commits?per_page=\(limit)") as? [[String: Any]] ?? []
        return list.compactMap { c in
            guard let sha = c["sha"] as? String, let commit = c["commit"] as? [String: Any] else { return nil }
            let author = commit["author"] as? [String: Any]
            return SiteCommit(sha: sha, message: commit["message"] as? String ?? "", date: Self.date(author?["date"]),
                              author: (c["author"] as? [String: Any])?["login"] as? String ?? author?["name"] as? String ?? "",
                              url: URL(string: c["html_url"] as? String ?? ""))
        }
    }

    func commitFiles(_ sha: String) async throws -> [ChangedFile] {
        let c = try await request("\(r)/commits/\(sha)") as? [String: Any]
        return (c?["files"] as? [[String: Any]] ?? []).compactMap {
            guard let p = $0["filename"] as? String else { return nil }
            return ChangedFile(path: p, status: $0["status"] as? String ?? "modified")
        }
    }

    private func treeMap(commit sha: String) async throws -> (tree: String, files: [String: String]) {
        let c = try await request("\(r)/git/commits/\(sha)") as? [String: Any]
        guard let treeSha = (c?["tree"] as? [String: Any])?["sha"] as? String else { throw StudioError("Couldn't read that change.") }
        let t = try await request("\(r)/git/trees/\(treeSha)?recursive=1") as? [String: Any]
        var map: [String: String] = [:]
        for e in t?["tree"] as? [[String: Any]] ?? [] where e["type"] as? String == "blob" {
            if let p = e["path"] as? String, let s = e["sha"] as? String { map[p] = s }
        }
        return (treeSha, map)
    }

    /// Makes a proposed change that puts back every file a past change touched, as it was before.
    /// Refuses if a later change edited the same files, because undoing would wipe that out too.
    func proposeUndo(_ commit: SiteCommit) async throws -> PullRequest {
        let info = try await request(r) as? [String: Any] ?? [:]
        let main = info["default_branch"] as? String ?? "main"
        let ref = try await request("\(r)/git/ref/heads/\(main)") as? [String: Any]
        guard let headSha = (ref?["object"] as? [String: Any])?["sha"] as? String else { throw StudioError("Couldn't read the website from GitHub.") }
        let full = try await request("\(r)/git/commits/\(commit.sha)") as? [String: Any]
        guard let parent = (full?["parents"] as? [[String: Any]])?.first?["sha"] as? String else {
            throw StudioError("That's the very first version of the website, so there's nothing before it to go back to.")
        }
        let files = try await commitFiles(commit.sha).map(\.path).filter { $0 != "CNAME" }
        guard !files.isEmpty else { throw StudioError("That change didn't touch any files that can be undone.") }
        let (headTree, now) = try await treeMap(commit: headSha)
        let (_, after) = try await treeMap(commit: commit.sha)
        let (_, before) = try await treeMap(commit: parent)

        let changedSince = files.filter { now[$0] != after[$0] }
        if !changedSince.isEmpty {
            throw StudioError("Later changes also edited \(changedSince.joined(separator: ", ")), so undoing this one would wipe those out too. Undo the later changes first, or make a new change instead.")
        }
        var entries: [[String: Any]] = []
        for path in files {
            if let sha = before[path] {
                entries.append(["path": path, "mode": "100644", "type": "blob", "sha": sha])
            } else {
                entries.append(["path": path, "mode": "100644", "type": "blob", "sha": NSNull()]) // it was new, so remove it
            }
        }
        let tree = try await request("\(r)/git/trees", method: "POST", body: ["base_tree": headTree, "tree": entries]) as? [String: Any]
        let title = "Undo: \(commit.title)"
        let newCommit = try await request("\(r)/git/commits", method: "POST", body: ["message": title, "tree": tree?["sha"] as? String ?? "", "parents": [headSha]]) as? [String: Any]
        let branch = "studio/undo-\(commit.sha.prefix(7))-\(Int(Date().timeIntervalSince1970))"
        _ = try await request("\(r)/git/refs", method: "POST", body: ["ref": "refs/heads/\(branch)", "sha": newCommit?["sha"] as? String ?? ""])
        let body = "**Made in the Site Studio app.** Puts back \(files.joined(separator: ", ")) as they were before \"\(commit.title)\" (\(commit.sha.prefix(7)))."
        let pr = try await request("\(r)/pulls", method: "POST", body: ["title": title, "head": branch, "base": main, "body": body]) as? [String: Any]
        guard let pull = GitHub.pullRequest(pr) else { throw StudioError("GitHub didn't create the proposed change.") }
        return pull
    }

    // MARK: Waiting changes

    func pullDetail(_ pr: PullRequest) async throws -> PullDetail {
        async let j = request("\(r)/pulls/\(pr.number)")
        async let f = request("\(r)/pulls/\(pr.number)/files?per_page=100")
        let json = try await j as? [String: Any] ?? [:]
        let files = (try await f as? [[String: Any]] ?? []).compactMap { x -> ChangedFile? in
            guard let p = x["filename"] as? String else { return nil }
            return ChangedFile(path: p, status: x["status"] as? String ?? "modified")
        }
        return PullDetail(pr: pr, body: json["body"] as? String ?? "",
                          author: (json["user"] as? [String: Any])?["login"] as? String ?? "",
                          files: files,
                          headSha: (json["head"] as? [String: Any])?["sha"] as? String ?? "",
                          mergeable: json["mergeable"] as? Bool)
    }

    /// The text of the changed files on the proposed change, for the preview.
    func textFiles(_ paths: [String], at sha: String) async throws -> [String: String] {
        var out: [String: String] = [:]
        for path in paths where GitHub.isText(path) {
            let encoded = path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? path
            let (status, json) = await peek("\(r)/contents/\(encoded)?ref=\(sha)")
            guard status == 200, let obj = json as? [String: Any] else { continue }
            let b64 = (obj["content"] as? String ?? "").replacingOccurrences(of: "\n", with: "")
            out[path] = String(decoding: Data(base64Encoded: b64) ?? Data(), as: UTF8.self)
        }
        return out
    }

    // MARK: Tidying up

    func branches() async throws -> [BranchInfo] {
        let info = try await request(r) as? [String: Any] ?? [:]
        let main = info["default_branch"] as? String ?? "main"
        let list = try await request("\(r)/branches?per_page=100") as? [[String: Any]] ?? []
        let open = Set(try await openPullRequests().map(\.branch))
        var out: [BranchInfo] = []
        for b in list {
            guard let name = b["name"] as? String, name != main, name != "gh-pages" else { continue }
            let encoded = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? name
            let cmp = try? await request("\(r)/compare/\(main)...\(encoded)") as? [String: Any]
            let ahead = cmp?["ahead_by"] as? Int ?? 1
            out.append(BranchInfo(name: name, finished: ahead == 0, hasOpenChange: open.contains(name)))
        }
        return out.sorted { ($0.finished ? 0 : 1, $0.name) < ($1.finished ? 0 : 1, $1.name) }
    }
}
