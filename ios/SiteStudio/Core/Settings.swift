import Foundation
import Security

// Keys are kept in the iPhone/iPad Keychain, the same secure store Apple uses for passwords.
enum Keychain {
    private static let service = "com.ryanzhupiano.sitestudio"

    static func get(_ key: String) -> String {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    static func set(_ key: String, _ value: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

enum AIEngineChoice: String, CaseIterable, Identifiable {
    case automatic, apple, local, gemini, formsOnly
    var id: String { rawValue }
    var label: String {
        switch self {
        case .automatic: return "Automatic"
        case .apple: return "Apple Intelligence (on this device)"
        case .local: return "Downloaded AI (on this device)"
        case .gemini: return "Google Gemini (free, online)"
        case .formsOnly: return "No AI, forms only"
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    @Published var githubToken: String { didSet { Keychain.set("github", githubToken) } }
    @Published var geminiKey: String { didSet { Keychain.set("gemini", geminiKey) } }
    @Published var repo: String { didSet { UserDefaults.standard.set(repo, forKey: "repo") } }
    @Published var engine: AIEngineChoice { didSet { UserDefaults.standard.set(engine.rawValue, forKey: "engine") } }
    @Published var geminiModel: String { didSet { UserDefaults.standard.set(geminiModel, forKey: "geminiModel") } }

    init() {
        githubToken = Keychain.get("github")
        geminiKey = Keychain.get("gemini")
        repo = UserDefaults.standard.string(forKey: "repo") ?? "ryanzhu193/ryanzhupiano-site"
        engine = AIEngineChoice(rawValue: UserDefaults.standard.string(forKey: "engine") ?? "") ?? .automatic
        geminiModel = UserDefaults.standard.string(forKey: "geminiModel") ?? ""
    }

    var hasGitHub: Bool { !githubToken.trimmingCharacters(in: .whitespaces).isEmpty && repo.contains("/") }
    var github: GitHub { GitHub(token: githubToken, repo: repo.trimmingCharacters(in: .whitespacesAndNewlines)) }

    func forgetKeys() {
        githubToken = ""
        geminiKey = ""
    }
}
