import Foundation
import Security

enum ClaudeModel: String, CaseIterable, Identifiable, Codable {
    case sonnet = "claude-sonnet-5-5"
    case opus = "claude-opus-5-5"
    case haiku = "claude-haiku-5-5"

    var id: String { rawValue }

    var name: String {
        switch self {
        case .sonnet: return "Sonnet 5.5"
        case .opus: return "Opus 5.5"
        case .haiku: return "Haiku 5.5"
        }
    }

    var blurb: String {
        switch self {
        case .sonnet: return "Balanced. Good for most things"
        case .opus: return "Smartest. For harder builds"
        case .haiku: return "Fastest and cheapest. For small jobs"
        }
    }

    /// US dollars per million tokens, from platform.claude.com pricing (December 2026).
    private func rates(input: Int) -> (input: Double, output: Double) {
        switch self {
        case .sonnet: return (2, 10)
        case .opus: return (4, 20)
        case .haiku: return input > 100_000 ? (0.5, 2.5) : (0.1, 0.5)
        }
    }

    var priceText: String {
        let r = rates(input: 0)
        return String(format: "$%g in / $%g out per million tokens", r.input, r.output)
    }

    func cost(input: Int, output: Int) -> Double {
        let r = rates(input: input)
        return (Double(input) * r.input + Double(output) * r.output) / 1_000_000
    }
}

struct ClaudeError: LocalizedError {
    let message: String
    var needsCredit = false
    var errorDescription: String? { message }
}

/// The API key lives in the iOS Keychain, never in the code or a settings file.
enum APIKey {
    private static let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "VibePrompt",
        kSecAttrAccount as String: "claudeAPI"
    ]

    static func save(_ value: String) {
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func load() -> String {
        var q = query
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess,
              let data = out as? Data else { return "" }
        return String(decoding: data, as: UTF8.self)
    }
}

@MainActor
enum Claude {
    /// Checks a key by listing models, which costs nothing.
    static func check(key: String) async throws {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=1")!)
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 { throw friendly(status: status, body: data) }
    }

    /// Streams one reply. Returns why Claude stopped.
    static func stream(model: ClaudeModel, system: String, user: String, effort: String,
                       onText: (String) -> Void,
                       onUsage: (_ input: Int, _ output: Int) -> Void) async throws -> String {
        let key = APIKey.load()
        guard !key.isEmpty else { throw ClaudeError(message: "Add your Claude API key in Settings.") }

        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 300
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model.rawValue,
            "max_tokens": 64000,
            "stream": true,
            "system": system,
            "output_config": ["effort": effort],
            "messages": [["role": "user", "content": user]]
        ] as [String: Any])

        let (bytes, response) = try await URLSession.shared.bytes(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status != 200 {
            var body = ""
            for try await line in bytes.lines { body += line }
            throw friendly(status: status, body: Data(body.utf8))
        }

        var input = 0
        var stop: String?
        for try await line in bytes.lines where line.hasPrefix("data:") {
            guard let event = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? [String: Any]
            else { continue }
            switch event["type"] as? String {
            case "message_start":
                let usage = (event["message"] as? [String: Any])?["usage"] as? [String: Any]
                input = usage?["input_tokens"] as? Int ?? 0
                onUsage(input, 0)
            case "content_block_delta":
                if let delta = event["delta"] as? [String: Any],
                   delta["type"] as? String == "text_delta",
                   let text = delta["text"] as? String {
                    onText(text)
                }
            case "message_delta":
                stop = (event["delta"] as? [String: Any])?["stop_reason"] as? String ?? stop
                if let usage = event["usage"] as? [String: Any] {
                    onUsage(usage["input_tokens"] as? Int ?? input, usage["output_tokens"] as? Int ?? 0)
                }
            case "message_stop":
                return stop ?? "end_turn"
            case "error":
                let detail = (event["error"] as? [String: Any])?["message"] as? String
                throw ClaudeError(message: detail ?? "Claude hit a problem part way through.")
            default:
                break
            }
        }
        throw ClaudeError(message: "The connection dropped before Claude finished.")
    }

    private static func friendly(status: Int, body: Data) -> ClaudeError {
        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        let detail = (json?["error"] as? [String: Any])?["message"] as? String ?? ""
        if detail.localizedCaseInsensitiveContains("credit balance") || status == 402 {
            return ClaudeError(message: "You're out of Claude API credits. Top up, then try again.", needsCredit: true)
        }
        switch status {
        case 401, 403:
            return ClaudeError(message: "That API key didn't work. Check it in Settings.")
        case 429:
            return ClaudeError(message: "Too many requests or a spend limit was reached. Wait a minute and try again.")
        case 529:
            return ClaudeError(message: "Claude is very busy right now. Try again shortly.")
        default:
            return ClaudeError(message: detail.isEmpty ? "Something went wrong (HTTP \(status))." : detail)
        }
    }
}
