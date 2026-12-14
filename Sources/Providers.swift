import Foundation
import Security
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Listed in the order the app prefers them: your plans first, paid credits last.
enum Route: String, CaseIterable, Identifiable {
    case chatgpt, copilot, claudeCode, claudeChat, apple, claudeAPI, openaiAPI
    var id: String { rawValue }

    var label: String {
        switch self {
        case .chatgpt: return "ChatGPT (your plan)"
        case .copilot: return "Copilot (your plan)"
        case .claudeCode: return "Claude Code app (your plan)"
        case .claudeChat: return "Claude app (your plan)"
        case .apple: return "Apple on device (free)"
        case .claudeAPI: return "Claude API (credits)"
        case .openaiAPI: return "OpenAI API (credits)"
        }
    }

    /// Routes that can turn your words into a prompt inside this app.
    static let writers: [Route] = [.chatgpt, .apple, .claudeAPI, .openaiAPI]
    var opensAnotherApp: Bool { self == .claudeCode || self == .claudeChat }

    /// Shown before anything that can cost money. Nil means no warning is needed.
    var costWarning: String? {
        switch self {
        case .claudeAPI:
            return "This uses Claude API credits, not your chat limits. Claude Max and Team include some monthly credits; otherwise you pay for them."
        case .openaiAPI:
            return "This uses paid OpenAI API credits. Your ChatGPT plan does not cover it."
        case .copilot:
            return "This starts a Copilot agent task from your plan's allowance. If you allow paid extra usage on GitHub, going over it is billed."
        default:
            return nil
        }
    }
}

struct AIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// API keys live in the iOS Keychain, never in UserDefaults or the source.
enum Keychain {
    private static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "VibePrompt",
         kSecAttrAccount as String: account]
    }

    static func set(_ value: String, for account: String) {
        SecItemDelete(query(account) as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query(account)
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func get(_ account: String) -> String {
        var q = query(account)
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

enum AI {
    /// Never falls back to another route by itself, so nothing paid happens without your say-so.
    static func complete(route: Route, model: String, system: String, user: String) async throws -> String {
        switch route {
        case .apple: return try await apple(system: system, user: user)
        case .chatgpt: return try await plan(model: model, system: system, user: user)
        case .claudeAPI: return try await claude(model: model, system: system, user: user)
        case .openaiAPI: return try await openai(model: model, system: system, user: user)
        case .copilot, .claudeCode, .claudeChat:
            throw AIError(message: "\(route.label) can build, but can't write prompts inside this app.")
        }
    }

    /// Lists the models you can use, so model names never need hard-coding.
    static func models(for route: Route) async throws -> [String] {
        switch route {
        case .chatgpt:
            var req = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
            let token = try await ChatGPTAuth.shared.accessToken()
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let json = try await send(req)
            let items = json["models"] as? [[String: Any]] ?? []
            return items.filter { $0["visibility"] as? String == "list" }.compactMap { $0["slug"] as? String }
        case .claudeAPI, .openaiAPI:
            let url = route == .claudeAPI ? "https://api.anthropic.com/v1/models?limit=100"
                                          : "https://api.openai.com/v1/models"
            let json = try await send(try request(route, url: url))
            let items = json["data"] as? [[String: Any]] ?? []
            return items.compactMap { $0["id"] as? String }.sorted()
        default:
            return []
        }
    }

    /// ChatGPT plan usage. This route requires streaming and store: false.
    private static func plan(model: String, system: String, user: String) async throws -> String {
        var name = model
        if name.isEmpty { name = try await models(for: .chatgpt).first ?? "" }
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        req.timeoutInterval = 300
        let token = try await ChatGPTAuth.shared.accessToken()
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        try setBody(&req, ["model": name, "instructions": system,
                           "input": [["role": "user", "content": user]],
                           "store": false, "stream": true])

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            var body = ""
            for try await line in bytes.lines { body += line }
            let json = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any]
            throw planError(json?["error"] as? [String: Any], status: status)
        }

        var text = ""
        for try await line in bytes.lines where line.hasPrefix("data:") {
            guard let event = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any]
            else { continue }
            switch event["type"] as? String {
            case "response.output_text.delta":
                text += event["delta"] as? String ?? ""
            case "response.completed":
                return text
            case "response.failed":
                throw planError((event["response"] as? [String: Any])?["error"] as? [String: Any], status: status)
            case "response.incomplete":
                return text + "\n\n[Cut off before finishing]"
            case "error":
                throw planError(event, status: status)
            default:
                break
            }
        }
        throw AIError(message: "The connection dropped before ChatGPT finished.")
    }

    private static func planError(_ error: [String: Any]?, status: Int) -> AIError {
        switch error?["code"] as? String {
        case "subscription_sharing_usage_limit_exceeded":
            return AIError(message: "Your ChatGPT plan limit (or the limit you set for this app) is used up. Check chatgpt.com/settings/usage. Wait, pick another plan route, or choose a credits route yourself.")
        case "subscription_sharing_user_not_eligible":
            return AIError(message: "This ChatGPT account can't share its plan with apps.")
        default:
            let detail = error?["message"] as? String ?? error?["code"] as? String
            return AIError(message: detail ?? "ChatGPT request failed (HTTP \(status)).")
        }
    }

    /// Starts a Copilot cloud agent task on your repository. It opens a pull request.
    static func copilot(repo: String, prompt: String) async throws -> URL {
        let parts = repo.split(separator: "/")
        guard parts.count == 2,
              let url = URL(string: "https://api.github.com/agents/repos/\(parts[0])/\(parts[1])/tasks") else {
            throw AIError(message: "Set your repository as owner/name in Settings.")
        }
        let token = Keychain.get("github")
        guard !token.isEmpty else { throw AIError(message: "Add your GitHub token in Settings.") }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("2026-03-10", forHTTPHeaderField: "X-GitHub-Api-Version")
        try setBody(&req, ["prompt": prompt, "create_pull_request": true])
        let json = try await send(req)
        guard let link = (json["html_url"] as? String).flatMap(URL.init(string:)) else {
            throw AIError(message: "Copilot accepted the task but returned no link. Check github.com/copilot/agents.")
        }
        return link
    }

    private static func apple(system: String, user: String) async throws -> String {
        #if canImport(FoundationModels)
        if #available(iOS 26.0, *) {
            guard case .available = SystemLanguageModel.default.availability else {
                throw AIError(message: "Apple's on-device model isn't available. Turn on Apple Intelligence (iPhone 15 Pro or newer) and wait for it to download.")
            }
            let session = LanguageModelSession(instructions: system)
            return try await session.respond(to: user).content
        }
        #endif
        throw AIError(message: "The on-device model needs iOS 26 or later.")
    }

    private static func claude(model: String, system: String, user: String) async throws -> String {
        var req = try request(.claudeAPI, url: "https://api.anthropic.com/v1/messages")
        try setBody(&req, [
            "model": model,
            "max_tokens": 16000,
            "system": system,
            "messages": [["role": "user", "content": user]]
        ])
        let json = try await send(req)
        let blocks = json["content"] as? [[String: Any]] ?? []
        var text = blocks.compactMap { $0["text"] as? String }.joined()
        if text.isEmpty { throw AIError(message: "Claude returned no text.") }
        if json["stop_reason"] as? String == "max_tokens" {
            text += "\n\n[Cut off: reply hit the length limit]"
        }
        return text
    }

    private static func openai(model: String, system: String, user: String) async throws -> String {
        var req = try request(.openaiAPI, url: "https://api.openai.com/v1/responses")
        try setBody(&req, ["model": model, "instructions": system, "input": user])
        let json = try await send(req)
        let output = json["output"] as? [[String: Any]] ?? []
        let text = output
            .flatMap { $0["content"] as? [[String: Any]] ?? [] }
            .compactMap { $0["text"] as? String }
            .joined()
        if text.isEmpty { throw AIError(message: "ChatGPT returned no text.") }
        return text
    }

    private static func request(_ route: Route, url: String) throws -> URLRequest {
        let key = Keychain.get(route.rawValue)
        guard !key.isEmpty else {
            throw AIError(message: "Add your \(route.label) key in Settings.")
        }
        var req = URLRequest(url: URL(string: url)!)
        req.timeoutInterval = 300
        if route == .claudeAPI {
            req.setValue(key, forHTTPHeaderField: "x-api-key")
            req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        return req
    }

    private static func setBody(_ req: inout URLRequest, _ body: [String: Any]) throws {
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
    }

    private static func send(_ req: URLRequest) async throws -> [String: Any] {
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let detail = (json["error"] as? [String: Any])?["message"] as? String
                ?? json["message"] as? String
            throw AIError(message: detail ?? "Request failed (HTTP \(status)).")
        }
        return json
    }
}

enum Prompts {
    static let builder = """
    You turn a rambling spoken request into a precise prompt for an AI coding assistant.
    The text is speech-to-text, so fix obvious mis-hearings, filler words and self-corrections \
    (the latest correction wins).
    Output only the finished prompt, with these headings:
    Goal
    Requirements
    Constraints
    Done when
    Assumptions to confirm
    Keep every detail the speaker gave. Do not invent features. Put anything you had to guess \
    under "Assumptions to confirm". Do not write any code yourself.
    """

    static let reviser = """
    You edit an existing coding prompt using a spoken change request (speech-to-text).
    Apply the change, keep everything else, keep the same headings, and output only the full revised prompt.
    """

    static let coder = """
    You are an expert software engineer. Build exactly what the prompt asks. Give complete, \
    runnable files with their file names, then short steps to run them. \
    For web apps, put everything in a single HTML file.
    """
}
