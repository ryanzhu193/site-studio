import Foundation

// Talks to GitHub, where the website's files live. Every change goes on its own
// new branch with a pull request; nothing is written straight to the main branch.
struct GitHub {
    var token: String
    var repo: String // "owner/name"

    private static let textExtensions: Set<String> = ["html", "htm", "css", "js", "json", "webmanifest", "md", "txt", "xml", "svg"]

    static func isText(_ path: String) -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        if name == "CNAME" || name == ".nojekyll" { return true }
        return textExtensions.contains((name as NSString).pathExtension.lowercased())
    }

    private func request(_ path: String, method: String = "GET", body: Any? = nil) async throws -> Any? {
        guard let url = URL(string: "https://api.github.com" + path) else { throw StudioError("Bad GitHub address.") }
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Bearer \(token.trimmingCharacters(in: .whitespacesAndNewlines))", forHTTPHeaderField: "Authorization")
        req.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw StudioError("Couldn't reach GitHub. Check your internet connection and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = data.isEmpty ? nil : try? JSONSerialization.jsonObject(with: data)
        guard (200..<300).contains(status) else {
            let message = (json as? [String: Any])?["message"] as? String ?? ""
            throw StudioError(explain(status, message))
        }
        return json
    }

    private func explain(_ status: Int, _ message: String) -> String {
        switch status {
        case 401: return "The GitHub token wasn't accepted. It may have expired; make a new one and paste it in Settings."
        case 403 where message.lowercased().contains("rate limit"): return "GitHub says too many requests. Wait a few minutes and try again."
        case 403: return "The GitHub token is missing a permission. It needs Contents and Pull requests set to Read and write."
        case 404: return "GitHub couldn't find the website project \"\(repo)\". Check its name in Settings, and that the token was made for it."
        case 405, 409: return "This change clashes with another change published after it was made. Discard it and make it again."
        default: return "GitHub said: \(message.isEmpty ? "error \(status)" : message)"
        }
    }

    private var r: String { "/repos/\(repo)" }

    func test() async throws -> String {
        let info = try await request(r) as? [String: Any] ?? [:]
        if let perms = info["permissions"] as? [String: Any], perms["push"] as? Bool == false {
            throw StudioError("The GitHub token can read the website but can't save changes. Give it Contents: Read and write.")
        }
        return "GitHub token works (\(info["full_name"] as? String ?? repo))."
    }

    func loadSite(progress: @escaping (Int, Int) -> Void) async throws -> SiteSnapshot {
        let info = try await request(r) as? [String: Any] ?? [:]
        let branch = info["default_branch"] as? String ?? "main"
        let ref = try await request("\(r)/git/ref/heads/\(branch)") as? [String: Any]
        guard let sha = (ref?["object"] as? [String: Any])?["sha"] as? String else { throw StudioError("Couldn't read the website from GitHub.") }
        let commit = try await request("\(r)/git/commits/\(sha)") as? [String: Any]
        guard let treeSha = (commit?["tree"] as? [String: Any])?["sha"] as? String else { throw StudioError("Couldn't read the website from GitHub.") }
        let tree = try await request("\(r)/git/trees/\(treeSha)?recursive=1") as? [String: Any]
        let entries = (tree?["tree"] as? [[String: Any]] ?? []).filter { $0["type"] as? String == "blob" }
        let paths = Set(entries.compactMap { $0["path"] as? String })
        let textEntries = entries.filter {
            guard let p = $0["path"] as? String else { return false }
            return GitHub.isText(p) && ($0["size"] as? Int ?? 0) <= 300_000
        }
        var text: [String: String] = [:]
        var done = 0
        let total = textEntries.count
        try await withThrowingTaskGroup(of: (String, String).self) { group in
            for entry in textEntries {
                guard let path = entry["path"] as? String, let blobSha = entry["sha"] as? String else { continue }
                group.addTask {
                    let blob = try await request("\(r)/git/blobs/\(blobSha)") as? [String: Any]
                    let b64 = (blob?["content"] as? String ?? "").replacingOccurrences(of: "\n", with: "")
                    let data = Data(base64Encoded: b64) ?? Data()
                    return (path, String(decoding: data, as: UTF8.self))
                }
            }
            for try await (path, content) in group {
                text[path] = content
                done += 1
                progress(done, total)
            }
        }
        let cname = text["CNAME"]?.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init) ?? ""
        let live = URL(string: cname.isEmpty ? "https://github.com/\(repo)" : "https://\(cname)/")!
        return SiteSnapshot(branch: branch, sha: sha, text: text, allPaths: paths, liveURL: live, rawBase: "https://raw.githubusercontent.com/\(repo)/\(sha)/")
    }

    /// Saves the changes on a new branch and opens a pull request.
    func propose(site: SiteSnapshot, changes: [String: FileChange], title: String, body: String, branchName: String, status: @escaping (String) -> Void) async throws -> PullRequest {
        guard branchName != site.branch else { throw StudioError("Refusing to save straight to the main branch.") }
        guard changes["CNAME"] == nil else { throw StudioError("Refusing to change CNAME (it connects your domain).") }
        let commit = try await request("\(r)/git/commits/\(site.sha)") as? [String: Any]
        guard let baseTree = (commit?["tree"] as? [String: Any])?["sha"] as? String else { throw StudioError("Couldn't read the website from GitHub.") }
        status("Uploading files")
        var entries: [[String: Any]] = []
        for (path, change) in changes.sorted(by: { $0.key < $1.key }) {
            let content = change.base64 ?? Data((change.text ?? "").utf8).base64EncodedString()
            let blob = try await request("\(r)/git/blobs", method: "POST", body: ["content": content, "encoding": "base64"]) as? [String: Any]
            guard let blobSha = blob?["sha"] as? String else { throw StudioError("GitHub didn't accept a file.") }
            entries.append(["path": path, "mode": "100644", "type": "blob", "sha": blobSha])
        }
        let tree = try await request("\(r)/git/trees", method: "POST", body: ["base_tree": baseTree, "tree": entries]) as? [String: Any]
        let newCommit = try await request("\(r)/git/commits", method: "POST", body: ["message": title, "tree": tree?["sha"] as? String ?? "", "parents": [site.sha]]) as? [String: Any]
        status("Creating the proposed change")
        _ = try await request("\(r)/git/refs", method: "POST", body: ["ref": "refs/heads/\(branchName)", "sha": newCommit?["sha"] as? String ?? ""])
        let pr = try await request("\(r)/pulls", method: "POST", body: ["title": title, "head": branchName, "base": site.branch, "body": body]) as? [String: Any]
        guard let pull = GitHub.pullRequest(pr) else { throw StudioError("GitHub didn't create the proposed change.") }
        return pull
    }

    static func pullRequest(_ json: [String: Any]?) -> PullRequest? {
        guard let json, let number = json["number"] as? Int, let url = URL(string: json["html_url"] as? String ?? "") else { return nil }
        let branch = (json["head"] as? [String: Any])?["ref"] as? String ?? ""
        let created = ISO8601DateFormatter().date(from: json["created_at"] as? String ?? "")
        return PullRequest(number: number, title: json["title"] as? String ?? "Change", url: url, branch: branch, created: created)
    }

    func openPullRequests() async throws -> [PullRequest] {
        let list = try await request("\(r)/pulls?state=open&per_page=50") as? [[String: Any]] ?? []
        return list.compactMap { GitHub.pullRequest($0) }
    }

    func publish(_ pr: PullRequest) async throws {
        _ = try await request("\(r)/pulls/\(pr.number)/merge", method: "PUT", body: ["merge_method": "squash", "commit_title": pr.title])
        await deleteBranch(pr.branch)
    }

    func discard(_ pr: PullRequest) async throws {
        _ = try await request("\(r)/pulls/\(pr.number)", method: "PATCH", body: ["state": "closed"])
        await deleteBranch(pr.branch)
    }

    private func deleteBranch(_ name: String) async {
        guard !name.isEmpty else { return }
        _ = try? await request("\(r)/git/refs/heads/\(name)", method: "DELETE")
    }
}
