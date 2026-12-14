import AuthenticationServices
import CryptoKit
import Network
import UIKit

/// "Sign in with ChatGPT": requests are counted against your ChatGPT plan, not API credits.
/// Follows https://developers.openai.com/siwc (open-source / locally run apps).
@MainActor
final class ChatGPTAuth: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = ChatGPTAuth()

    private struct Account: Codable {
        var hostID: String
        var clientID: String?
        var idToken: String?
        var accessToken: String?
        var refreshToken: String?
        var expires: Date?
        var email: String?
    }

    @Published private(set) var signedIn = false
    @Published private(set) var email = ""

    private var account: Account { didSet { persist() } }
    private var session: ASWebAuthenticationSession?
    private var refreshing: Task<String, Error>?

    private let authorizeURL = "https://auth.openai.com/api/accounts/authorize"
    private let tokenURL = URL(string: "https://auth.openai.com/api/accounts/oauth/token")!
    private let redirect = "http://127.0.0.1:1455/auth/callback"
    private let resource = "https://api.openai.com/v1"
    private let planScope = "chatgpt.tokens.use.direct"

    private override init() {
        if let data = Keychain.get("chatgpt-account").data(using: .utf8),
           let saved = try? JSONDecoder().decode(Account.self, from: data) {
            account = saved
        } else {
            account = Account(hostID: "urn:uuid:\(UUID().uuidString.lowercased())")
        }
        super.init()
        persist()
    }

    private func persist() {
        if let data = try? JSONEncoder().encode(account) {
            Keychain.set(String(decoding: data, as: UTF8.self), for: "chatgpt-account")
        }
        signedIn = account.refreshToken != nil
        email = account.email ?? ""
    }

    func signIn() async throws {
        let state = Self.random()
        let nonce = Self.random()
        let verifier = Self.random()
        let challenge = Self.base64url(Data(SHA256.hash(data: Data(verifier.utf8))))

        var query = [
            "client_id": account.clientID ?? "dynamic_agent_client",
            "ext_agent_host_id": account.hostID,
            "response_type": "code",
            "redirect_uri": redirect,
            "scope": "openid profile email offline_access resource.invoke \(planScope)",
            "resource": resource,
            "state": state,
            "nonce": nonce,
            "code_challenge_method": "S256",
            "code_challenge": challenge
        ]
        if account.clientID == nil { query["agent_name_hint"] = "VibePrompt" }
        if let hint = account.idToken { query["id_token_hint"] = hint }

        // OpenAI only redirects to 127.0.0.1, so listen there while the sign-in page is open.
        let server = Loopback(state: state)
        try await server.start()
        defer { server.stop() }

        let url = URL(string: "\(authorizeURL)?\(Self.form(query))")!
        try await browse(url)

        guard let result = server.result else { throw AIError(message: "Sign-in didn't finish.") }
        if let failure = result["error"] { throw AIError(message: "Sign-in failed: \(failure)") }
        guard let code = result["code"],
              let clientID = result["client_id"] ?? account.clientID else {
            throw AIError(message: "Sign-in reply was incomplete.")
        }
        if let known = account.clientID, known != clientID {
            throw AIError(message: "Sign-in reply didn't match this app.")
        }
        account.clientID = clientID

        let json = try await token([
            "grant_type": "authorization_code",
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "redirect_uri": redirect,
            "resource": resource
        ])
        // The ID token arrives straight from OpenAI over TLS; check it belongs to this attempt.
        let claims = Self.claims(json["id_token"] as? String ?? "")
        guard claims["nonce"] as? String == nonce,
              claims["iss"] as? String == "https://auth.openai.com" else {
            throw AIError(message: "Sign-in could not be verified.")
        }
        let granted = json["scope"] as? String ?? result["scope"] ?? ""
        guard granted.contains(planScope) else {
            throw AIError(message: "ChatGPT didn't grant plan usage to this app. Check your plan and try again.")
        }
        account.email = claims["email"] as? String
        store(json)
    }

    func signOut() async {
        if let refresh = account.refreshToken, let client = account.clientID,
           let config = URL(string: "https://auth.openai.com/.well-known/openid-configuration"),
           let (data, _) = try? await URLSession.shared.data(from: config),
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let endpoint = (json["revocation_endpoint"] as? String).flatMap(URL.init(string:)) {
            var req = URLRequest(url: endpoint)
            req.httpMethod = "POST"
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
            req.httpBody = Data(Self.form(["token": refresh, "token_type_hint": "refresh_token",
                                           "client_id": client]).utf8)
            _ = try? await URLSession.shared.data(for: req)
        }
        clearTokens()
    }

    /// A valid access token. Refresh tokens rotate, so only one refresh may run at a time.
    func accessToken() async throws -> String {
        if let token = account.accessToken, let expires = account.expires,
           expires > Date().addingTimeInterval(60) {
            return token
        }
        if let refreshing { return try await refreshing.value }
        let task = Task { try await refresh() }
        refreshing = task
        defer { refreshing = nil }
        return try await task.value
    }

    private func refresh() async throws -> String {
        guard let refresh = account.refreshToken, let client = account.clientID else {
            throw AIError(message: "Sign in with ChatGPT in Settings.")
        }
        let json = try await token([
            "grant_type": "refresh_token",
            "client_id": client,
            "refresh_token": refresh,
            "resource": resource
        ])
        store(json)
        guard let access = account.accessToken else { throw AIError(message: "Sign in with ChatGPT again.") }
        return access
    }

    private func token(_ fields: [String: String]) async throws -> [String: Any] {
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        req.httpBody = Data(Self.form(fields).utf8)
        let (data, response) = try await URLSession.shared.data(for: req)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            let code = json["error"] as? String
                ?? (json["error"] as? [String: Any])?["code"] as? String ?? "unknown"
            let dead = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired",
                        "refresh_token_invalidated", "refresh_token_reused"]
            if dead.contains(code) { clearTokens() }
            throw AIError(message: "ChatGPT sign-in expired or failed (\(code)). Sign in again in Settings.")
        }
        return json
    }

    private func store(_ json: [String: Any]) {
        var next = account
        next.accessToken = json["access_token"] as? String
        next.refreshToken = json["refresh_token"] as? String ?? next.refreshToken
        next.idToken = json["id_token"] as? String ?? next.idToken
        next.expires = Date().addingTimeInterval((json["expires_in"] as? NSNumber)?.doubleValue ?? 3600)
        account = next
    }

    private func clearTokens() {
        var next = account
        next.accessToken = nil
        next.refreshToken = nil
        next.expires = nil
        account = next
    }

    private func browse(_ url: URL) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            let web = ASWebAuthenticationSession(url: url, callbackURLScheme: "vibeprompt") { _, error in
                if let error { done.resume(throwing: error) } else { done.resume() }
            }
            web.presentationContextProvider = self
            session = web
            if !web.start() { done.resume(throwing: AIError(message: "Couldn't open the sign-in page.")) }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.keyWindow }
            .first ?? ASPresentationAnchor()
    }

    // MARK: Helpers

    private static func random() -> String {
        base64url(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
    }

    private static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func form(_ fields: [String: String]) -> String {
        let safe = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.map { key, value in
            "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")"
        }.joined(separator: "&")
    }

    private static func claims(_ jwt: String) -> [String: Any] {
        let parts = jwt.split(separator: ".")
        guard parts.count == 3 else { return [:] }
        var body = String(parts[1])
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        while body.count % 4 != 0 { body += "=" }
        guard let data = Data(base64Encoded: body) else { return [:] }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
    }
}

/// Resumes a continuation exactly once. Only used from the main queue.
private final class Once: @unchecked Sendable {
    private var waiting: CheckedContinuation<Void, Error>?
    init(_ waiting: CheckedContinuation<Void, Error>) { self.waiting = waiting }
    func finish(_ result: Result<Void, Error>) {
        waiting?.resume(with: result)
        waiting = nil
    }
}

/// A one-shot web server on 127.0.0.1 that catches the sign-in redirect.
/// Everything runs on the main queue.
@MainActor
private final class Loopback {
    private let state: String
    private var listener: NWListener?
    var result: [String: String]?

    init(state: String) { self.state = state }

    func start() async throws {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: 1455)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.handle(connection) }
        }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            let once = Once(ready)
            listener.stateUpdateHandler = { status in
                switch status {
                case .ready: once.finish(.success(()))
                case .failed(let error), .waiting(let error): once.finish(.failure(error))
                case .cancelled: once.finish(.failure(CancellationError()))
                default: break
                }
            }
            listener.start(queue: .main)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ connection: NWConnection) {
        connection.start(queue: .main)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, _, _ in
            MainActor.assumeIsolated { self?.reply(to: connection, request: data) }
        }
    }

    private func reply(to connection: NWConnection, request: Data?) {
        let text = String(decoding: request ?? Data(), as: UTF8.self)
        let parts = text.split(separator: " ")
        var response = "HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
        if parts.count > 1,
           let url = URLComponents(string: "http://127.0.0.1\(parts[1])"),
           url.path == "/auth/callback" {
            var values: [String: String] = [:]
            for item in url.queryItems ?? [] { values[item.name] = item.value ?? "" }
            if values["state"] == state {
                result = values
                // Jumping to the app's own scheme closes the sign-in sheet.
                response = "HTTP/1.1 302 Found\r\nLocation: vibeprompt://done\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"
            }
        }
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
