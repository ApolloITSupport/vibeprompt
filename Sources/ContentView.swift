import SwiftUI

struct ContentView: View {
    @StateObject private var store = Store()
    @StateObject private var dictation = Dictation()
    @ObservedObject private var launcher = Launcher.shared

    @AppStorage("writer") private var writerID = Route.apple.rawValue
    @AppStorage("builder") private var builderID = Route.claudeCode.rawValue
    @AppStorage("chatgptModel") private var chatgptModel = ""
    @AppStorage("claudeModel") private var claudeModel = "claude-sonnet-5-5"
    @AppStorage("openaiModel") private var openaiModel = ""
    @AppStorage("repo") private var repo = ""

    @State private var input = ""
    @State private var showSettings = false
    @State private var showHistory = false
    @State private var previewHTML: HTMLPage?
    @State private var charge: Charge?
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    private struct Charge {
        let message: String
        let proceed: @MainActor () -> Void
    }

    private var writer: Route { Route(rawValue: writerID) ?? .apple }
    private var builder: Route { Route(rawValue: builderID) ?? .claudeCode }
    private var hasPrompt: Bool { !store.current.prompt.isEmpty }
    private var inputIsEmpty: Bool { input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func model(for route: Route) -> String {
        switch route {
        case .chatgpt: return chatgptModel
        case .claudeAPI: return claudeModel
        case .openaiAPI: return openaiModel
        default: return ""
        }
    }

    private let starters = [
        ("Web app", "A single-file HTML web app that works on a phone. It should "),
        ("iPhone app", "A SwiftUI iPhone app that "),
        ("Script", "A PowerShell script that "),
        ("Fix a bug", "Fix this bug. What happens: \nWhat should happen: \nCode or error: ")
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Write with", selection: $writerID) {
                        ForEach(Route.writers) { Text($0.label).tag($0.rawValue) }
                    }
                    Picker("Build with", selection: $builderID) {
                        ForEach(Route.allCases) { Text($0.label).tag($0.rawValue) }
                    }
                }
                inputSection
                if store.busy {
                    Section { HStack { ProgressView(); Text("Working...").padding(.leading, 8) } }
                }
                if let message = store.error ?? dictation.error {
                    Section { Text(message).foregroundStyle(.red) }
                }
                if hasPrompt { promptSection }
                resultSection
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("VibePrompt")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("History", systemImage: "clock") { showHistory = true }
                        .disabled(store.busy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("New", systemImage: "square.and.pencil") {
                        dictation.stop()
                        store.newProject()
                        input = ""
                        dictation.text = ""
                    }
                    .disabled(store.busy)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gear") { showSettings = true }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(isPresented: $showHistory) { HistoryView(store: store) }
            .sheet(item: $previewHTML) { PreviewSheet(page: $0) }
            .alert("Credits warning", isPresented: Binding(get: { charge != nil },
                                                            set: { if !$0 { charge = nil } }),
                   presenting: charge) { pending in
                Button("Continue") { pending.proceed() }
                Button("Cancel", role: .cancel) {}
            } message: { pending in
                Text(pending.message)
            }
        }
        .onChange(of: dictation.text) { _, heard in
            if dictation.isRecording { input = heard }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { dictation.stop() }
        }
        .onChange(of: launcher.dictate, initial: true) { _, wanted in
            guard wanted else { return }
            launcher.dictate = false
            startDictating()
        }
    }

    // MARK: Sections

    private var inputSection: some View {
        Section(hasPrompt ? "Change something" : "What do you want to build?") {
            TextField("Type it, or tap the mic and say it", text: $input, axis: .vertical)
                .lineLimit(4...14)
                .disabled(dictation.isRecording)

            if !hasPrompt {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack {
                        ForEach(starters, id: \.0) { name, text in
                            Button(name) { input = text + input }
                                .buttonStyle(.bordered)
                                .disabled(dictation.isRecording)
                        }
                    }
                }
                Button("Use my words as the prompt (no AI)") {
                    dictation.stop()
                    store.current.idea = input
                    store.current.prompt = input
                    input = ""
                    dictation.text = ""
                }
                .buttonStyle(.borderless)
                .disabled(store.busy || inputIsEmpty)
            }

            HStack {
                Button {
                    if dictation.isRecording { dictation.stop() } else { startDictating() }
                } label: {
                    Label(dictation.isRecording ? "Stop" : "Speak",
                          systemImage: dictation.isRecording ? "stop.circle.fill" : "mic.fill")
                }
                .buttonStyle(.bordered)
                .tint(dictation.isRecording ? .red : .accentColor)

                Spacer()

                Button(hasPrompt ? "Update prompt" : "Make prompt") {
                    confirm(writer) { makePrompt() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(store.busy || inputIsEmpty)
            }
        }
    }

    private var promptSection: some View {
        Section("Your prompt (tap to edit)") {
            TextField("Prompt", text: $store.current.prompt, axis: .vertical)
                .font(.callout)
                .lineLimit(5...30)

            Button(builder.opensAnotherApp ? "Copy and open in \(builder.label)" : "Build with \(builder.label)",
                   systemImage: "hammer.fill") {
                confirm(builder) { build() }
            }
            .disabled(store.busy)
            Button("Copy", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = store.current.prompt
            }
            ShareLink(item: store.current.prompt) {
                Label("Send to another app", systemImage: "square.and.arrow.up")
            }
        }
    }

    private var resultSection: some View {
        Section("Result") {
            if let link = store.current.link {
                Link("Open the Copilot task", destination: link)
            }
            if !store.current.result.isEmpty {
                Text(store.current.result)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
            }

            let blocks = CodeBlock.parse(store.current.result)
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                Button("Copy code \(index + 1) (\(block.language))", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = block.code
                }
                if block.isHTML {
                    Button("Preview web app \(index + 1)", systemImage: "play.fill") {
                        previewHTML = HTMLPage(html: block.code)
                    }
                }
            }

            // Brings an answer back from the Claude app so you can preview and keep it.
            HStack {
                Text("Paste a result from another app").font(.footnote)
                Spacer()
                PasteButton(payloadType: String.self) { strings in
                    Task { @MainActor in
                        store.current.result = strings.joined(separator: "\n")
                        store.archive()
                    }
                }
            }
        }
    }

    // MARK: Actions

    private func startDictating() {
        dictation.text = input
        Task { await dictation.start() }
    }

    /// Asks first whenever a route can cost money.
    private func confirm(_ route: Route, _ action: @escaping @MainActor () -> Void) {
        if let message = route.costWarning {
            charge = Charge(message: message, proceed: action)
        } else {
            action()
        }
    }

    private func makePrompt() {
        dictation.stop()
        let said = input
        let old = store.current.prompt
        let (route, name) = (writer, model(for: writer))
        store.run {
            try checkModel(route, name)
            let prompt: String
            if old.isEmpty {
                prompt = try await AI.complete(route: route, model: name, system: Prompts.builder, user: said)
                store.current.idea = said
            } else {
                prompt = try await AI.complete(route: route, model: name, system: Prompts.reviser,
                                               user: "CURRENT PROMPT:\n\(old)\n\nCHANGE:\n\(said)")
            }
            store.current.prompt = prompt
            input = ""
            dictation.text = ""
        }
    }

    private func build() {
        dictation.stop()
        let prompt = store.current.prompt
        let previous = store.current.result
        let (route, name, repository) = (builder, model(for: builder), repo)

        if route.opensAnotherApp {
            // The clipboard is a back-up in case the app doesn't pre-fill the whole prompt.
            UIPasteboard.general.string = prompt
            var url = URLComponents(string: route == .claudeCode ? "https://claude.ai/code/new"
                                                                 : "https://claude.ai/new")!
            url.queryItems = [URLQueryItem(name: "q", value: prompt)]
            store.archive()
            if let link = url.url { openURL(link) }
            return
        }

        store.run {
            if route == .copilot {
                store.current.link = try await AI.copilot(repo: repository, prompt: prompt)
                store.current.result = "Copilot is working on it. It will open a pull request in \(repository)."
                return
            }
            try checkModel(route, name)
            // Send the last build back so a change edits it instead of starting over.
            let user = previous.isEmpty ? prompt
                : "\(prompt)\n\nYour previous version is below. Update it to match the prompt above.\n\n\(previous)"
            store.current.result = try await AI.complete(route: route, model: name, system: Prompts.coder, user: user)
        }
    }

    private func checkModel(_ route: Route, _ name: String) throws {
        if (route == .claudeAPI || route == .openaiAPI) && name.isEmpty {
            throw AIError(message: "Pick a model for \(route.label) in Settings.")
        }
    }
}
