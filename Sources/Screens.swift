import SwiftUI
import WebKit

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var chatgpt = ChatGPTAuth.shared
    @AppStorage("writer") private var writerID = Route.apple.rawValue
    @AppStorage("builder") private var builderID = Route.claudeCode.rawValue
    @AppStorage("chatgptModel") private var chatgptModel = ""
    @AppStorage("claudeModel") private var claudeModel = "claude-sonnet-5-5"
    @AppStorage("openaiModel") private var openaiModel = ""
    @AppStorage("repo") private var repo = ""

    @State private var claudeKey = Keychain.get(Route.claudeAPI.rawValue)
    @State private var openaiKey = Keychain.get(Route.openaiAPI.rawValue)
    @State private var githubToken = Keychain.get("github")
    @State private var models: [Route: [String]] = [:]
    @State private var status = ""

    var body: some View {
        NavigationStack {
            Form {
                if !status.isEmpty { Section { Text(status).foregroundStyle(.red) } }

                Section {
                    if chatgpt.signedIn {
                        Text("Signed in \(chatgpt.email)")
                        modelPicker(.chatgpt, model: $chatgptModel)
                        Button("Sign out", role: .destructive) { Task { await chatgpt.signOut() } }
                    } else {
                        Button("Sign in with ChatGPT") { signIn() }
                    }
                    Link("Manage usage", destination: URL(string: "https://chatgpt.com/settings/usage")!)
                } header: {
                    Text("ChatGPT plan")
                } footer: {
                    Text("Keep credit use OFF for VibePrompt on the usage page. If you turn it on, ChatGPT can spend credits after your plan limit and this app can't tell.")
                }

                Section {
                    TextField("Repository (owner/name)", text: $repo)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("GitHub token", text: $githubToken)
                } header: {
                    Text("Copilot plan")
                } footer: {
                    Text("Needs a paid Copilot plan and a fine-grained token limited to this repository, with Agent tasks: read and write.")
                }

                Section("Claude plan") {
                    Text("Nothing to set up. Install the Claude app and sign in there.")
                        .font(.footnote)
                }

                keySection(.claudeAPI, key: $claudeKey, model: $claudeModel)
                keySection(.openaiAPI, key: $openaiKey, model: $openaiModel)
            }
            .navigationTitle("Settings")
            .toolbar {
                Button("Done") { dismiss() }
            }
            .onDisappear { saveKeys() }
        }
    }

    private func keySection(_ route: Route, key: Binding<String>, model: Binding<String>) -> some View {
        Section("Optional: \(route.label)") {
            SecureField("API key", text: key)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            modelPicker(route, model: model)
        }
    }

    @ViewBuilder
    private func modelPicker(_ route: Route, model: Binding<String>) -> some View {
        TextField(route == .chatgpt ? "Model (blank = first available)" : "Model", text: model)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
        Button("Load models") {
            saveKeys()
            status = ""
            Task {
                do { models[route] = try await AI.models(for: route) }
                catch { status = error.localizedDescription }
            }
        }
        if let list = models[route], !list.isEmpty {
            Menu("Choose from \(list.count) models") {
                ForEach(list, id: \.self) { id in
                    Button(id) { model.wrappedValue = id }
                }
            }
        }
    }

    private func signIn() {
        status = ""
        Task {
            do {
                try await chatgpt.signIn()
                writerID = Route.chatgpt.rawValue
                builderID = Route.chatgpt.rawValue
            } catch {
                status = error.localizedDescription
            }
        }
    }

    private func saveKeys() {
        let trim = { (s: String) in s.trimmingCharacters(in: .whitespacesAndNewlines) }
        Keychain.set(trim(claudeKey), for: Route.claudeAPI.rawValue)
        Keychain.set(trim(openaiKey), for: Route.openaiAPI.rawValue)
        Keychain.set(trim(githubToken), for: "github")
    }
}

struct HistoryView: View {
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.history) { project in
                    Button {
                        store.open(project)
                        dismiss()
                    } label: {
                        VStack(alignment: .leading) {
                            Text(project.title)
                            Text(project.updated, style: .date).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { store.history.remove(atOffsets: $0) }
            }
            .overlay { if store.history.isEmpty { Text("Nothing saved yet") } }
            .navigationTitle("History")
            .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct CodeBlock {
    let language: String
    let code: String

    var isHTML: Bool {
        language.lowercased() == "html" || code.lowercased().contains("<!doctype html")
    }

    static func parse(_ text: String) -> [CodeBlock] {
        var blocks: [CodeBlock] = []
        var language: String?
        var lines: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if let open = language {
                if trimmed == "```" {
                    blocks.append(CodeBlock(language: open, code: lines.joined(separator: "\n")))
                    language = nil
                    lines = []
                } else {
                    lines.append(line)
                }
            } else if trimmed.hasPrefix("```") {
                let name = String(trimmed.dropFirst(3))
                language = name.isEmpty ? "code" : name
            }
        }
        return blocks
    }
}

struct HTMLPage: Identifiable {
    let id = UUID()
    let html: String
}

struct PreviewSheet: View {
    let page: HTMLPage
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            WebView(html: page.html)
                .ignoresSafeArea(edges: .bottom)
                .navigationTitle("Preview")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Done") { dismiss() } }
        }
    }
}

struct WebView: UIViewRepresentable {
    let html: String

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: config)
        view.loadHTMLString(html, baseURL: URL(string: "https://preview.invalid"))
        return view
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
