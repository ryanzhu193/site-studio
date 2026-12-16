import Foundation

// Google's Gemini on its free tier (needs internet and a free key from Google AI Studio).
// Used on devices without Apple Intelligence, or when Ryan picks it in Settings.
struct GeminiInterpreter: Interpreter {
    var apiKey: String
    var preferredModel: String
    var onModelChosen: (String) -> Void = { _ in }

    var name: String { "Google Gemini" }

    private static let base = "https://generativelanguage.googleapis.com/v1beta"

    private static let actionSchema: [String: Any] = {
        let str: [String: Any] = ["type": "string"]
        let props: [String: Any] = [
            "kind": ["type": "string", "enum": ActionKind.allCases.map(\.rawValue) + ["unsupported"]],
            "target": str, "date": str, "city": str, "venue": str,
            "programme": ["type": "array", "items": str],
            "ensemble": str, "ticketsUrl": str, "url": str, "title": str, "subtitle": str,
            "instruction": str, "file": str, "group": str, "label": str, "note": str,
        ]
        return ["type": "object", "properties": props, "required": Array(props.keys).sorted()]
    }()

    private func send(_ path: String, method: String = "GET", body: [String: Any]? = nil) async throws -> [String: Any] {
        var req = URLRequest(url: URL(string: Self.base + path)!)
        req.httpMethod = method
        req.timeoutInterval = 180
        req.setValue(apiKey.trimmingCharacters(in: .whitespacesAndNewlines), forHTTPHeaderField: "x-goog-api-key")
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await URLSession.shared.data(for: req)
        } catch {
            throw StudioError("Couldn't reach Google's AI. Check your internet connection and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(status) else {
            let message = (json["error"] as? [String: Any])?["message"] as? String ?? ""
            throw GeminiError(status: status, message: message)
        }
        return json
    }

    struct GeminiError: LocalizedError {
        var status: Int
        var message: String
        var errorDescription: String? {
            switch status {
            case 400 where message.lowercased().contains("api key"), 401, 403:
                return "The Google AI key wasn't accepted. Check it in Settings (it starts with AIza or AQ.)."
            case 429:
                return "You've reached Google's free limit for now. Wait a minute and try again; the daily limit resets each day."
            case 500...:
                return "Google's AI had a hiccup. Please try again."
            default:
                return "Google's AI said: \(message.prefix(200))"
            }
        }
    }

    /// Free models the key can use, best first.
    func listModels() async throws -> [String] {
        let json = try await send("/models?pageSize=100")
        let skip = try NSRegularExpression(pattern: "image|tts|audio|live|embed|vision|aqa|learnlm|robotics|computer|native|exp|gemma|nano|veo|imagen")
        var ids: [String] = []
        for m in json["models"] as? [[String: Any]] ?? [] {
            let id = (m["name"] as? String ?? "").replacingOccurrences(of: "models/", with: "")
            let actions = m["supportedGenerationMethods"] as? [String] ?? m["supportedActions"] as? [String] ?? []
            guard id.hasPrefix("gemini-"),
                  skip.firstMatch(in: id, range: NSRange(id.startIndex..., in: id)) == nil,
                  actions.isEmpty || actions.contains("generateContent") else { continue }
            ids.append(id)
        }
        return ids.sorted { Self.score($0) > Self.score($1) }
    }

    private static func score(_ id: String) -> Double {
        var s = 0.0
        if let r = id.range(of: #"gemini-(\d+)(?:\.(\d+))?"#, options: .regularExpression) {
            let parts = id[r].dropFirst(7).split(separator: ".")
            s = (Double(parts.first ?? "0") ?? 0) * 100 + (Double(parts.dropFirst().first ?? "0") ?? 0)
        }
        s *= 10
        if id.contains("flash-lite") { s -= 3 } else if id.contains("flash") { s += 2 }
        if id.contains("preview") { s -= 5 }
        if id.contains("pro") || id.contains("argon") || id.contains("carbon") || id.contains("ultra") { s -= 100_000 }
        return s
    }

    private func generate(system: String, prompt: String, schema: [String: Any]) async throws -> [String: Any] {
        var candidates = preferredModel.isEmpty ? [] : [preferredModel]
        if candidates.isEmpty { candidates = Array(try await listModels().prefix(4)) }
        guard !candidates.isEmpty else { throw StudioError("Your Google AI key can't use any suitable model.") }
        var lastError: Error = StudioError("Google's AI didn't answer.")
        for model in candidates {
            let body: [String: Any] = [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": [["text": prompt]]]],
                "generationConfig": ["responseMimeType": "application/json", "responseJsonSchema": schema],
            ]
            do {
                let json = try await send("/models/\(model):generateContent", method: "POST", body: body)
                let candidate = (json["candidates"] as? [[String: Any]])?.first
                let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
                let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
                guard let data = text.data(using: .utf8), let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw StudioError("Google's AI answer came back garbled. Please try again.")
                }
                onModelChosen(model)
                return obj
            } catch let e as GeminiError where e.status == 429 || e.status == 404 {
                lastError = e
                continue // this model's free allowance is used up; try the next one
            }
        }
        throw lastError
    }

    func interpret(request: String, brief: String, today: String, attachments: [Attachment]) async throws -> ActionDraft {
        let obj = try await generate(system: Prompts.instructions + " Kinds: " + Prompts.kinds + ", unsupported.",
                                     prompt: Prompts.request(request, brief: brief, today: today, attachments: attachments),
                                     schema: Self.actionSchema)
        let data = try JSONSerialization.data(withJSONObject: obj)
        var draft = (try? JSONDecoder().decode(ActionDraft.self, from: data)) ?? ActionDraft()
        if draft.label.isEmpty { draft.label = draft.title }
        return draft
    }

    func rewrite(text: String, instruction: String) async throws -> String {
        let schema: [String: Any] = ["type": "object", "properties": ["text": ["type": "string"]], "required": ["text"]]
        let obj = try await generate(system: Prompts.rewriteInstructions, prompt: "TEXT: \(text)\n\nINSTRUCTION: \(instruction)", schema: schema)
        return obj["text"] as? String ?? text
    }

    /// Reads the site's text and lists typos and unclear wording. It only reports; it changes nothing.
    func proofread(_ blocks: [TextBlock]) async throws -> [CheckItem] {
        let text = blocks.map { "[\(pageName($0.page))] \($0.text)" }.joined(separator: "\n").prefix(30_000)
        let item: [String: Any] = ["type": "object", "properties": [
            "page": ["type": "string"], "quote": ["type": "string"], "suggestion": ["type": "string"]],
            "required": ["page", "quote", "suggestion"]]
        let schema: [String: Any] = ["type": "object", "properties": ["issues": ["type": "array", "items": item]], "required": ["issues"]]
        let system = """
        You proofread a concert pianist's website. List only real spelling, grammar and punctuation mistakes, \
        and wording that is clearly confusing. Don't comment on style or taste, and don't suggest new facts. \
        Names of musicians, pieces, venues and places are usually correct; leave them unless clearly misspelt. \
        For each issue give the page name, a short exact quote, and the corrected wording.
        """
        let obj = try await generate(system: system, prompt: String(text), schema: schema)
        return (obj["issues"] as? [[String: Any]] ?? []).prefix(30).map {
            let quote = $0["quote"] as? String ?? ""
            let fix = $0["suggestion"] as? String ?? ""
            return CheckItem(level: "warning", area: "Proofreading", message: "\"\(quote)\" → \"\(fix)\"", page: $0["page"] as? String ?? "", fix: "", safe: false, needsText: false)
        }
    }
}
