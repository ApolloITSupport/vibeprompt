import SwiftUI
import WebKit

/// Shown once, until a key is saved.
struct WelcomeView: View {
    @EnvironmentObject private var store: Store
    @State private var key = ""
    @State private var checking = false
    @State private var error = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image(systemName: "chevron.left.forwardslash.chevron.right")
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(Theme.onAccent)
                    .frame(width: 72, height: 72)
                    .background(Theme.accent, in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                Text("Build things by describing them")
                    .font(.largeTitle.bold())

                row("mic.fill", "Say or type it", "A rough idea is enough.")
                row("list.bullet.clipboard", "Check the plan", "Change anything before it's built.")
                row("play.fill", "Try it", "Web apps run right here on your phone.")

                VStack(alignment: .leading, spacing: 12) {
                    Text("Connect Claude").font(.headline)
                    SecureField("Paste your Claude API key", text: $key)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(12)
                        .background(Theme.code, in: RoundedRectangle(cornerRadius: 12))
                    if !error.isEmpty {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                    Button(checking ? "Checking..." : "Get started") { connect() }
                        .buttonStyle(BigButtonStyle())
                        .disabled(checking || key.isEmpty)
                    Link("Get a key from the Claude Console",
                         destination: URL(string: "https://platform.claude.com/settings/keys")!)
                        .font(.subheadline)
                    Text("Each plan and build uses API credits. The app shows roughly what each one cost. Your key is kept in the iPhone Keychain.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .card()

                Button("Skip: just use the Claude app") { store.showWelcome = false }
                    .frame(maxWidth: .infinity)
            }
            .padding(24)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
    }

    private func row(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .foregroundStyle(Theme.accent)
                .frame(width: 44, height: 44)
                .background(Theme.soft, in: Circle())
            VStack(alignment: .leading) {
                Text(title).font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func connect() {
        let value = key.trimmingCharacters(in: .whitespacesAndNewlines)
        checking = true
        error = ""
        Task {
            do {
                try await Claude.check(key: value)
                APIKey.save(value)
                store.showWelcome = false
            } catch {
                self.error = error.localizedDescription
            }
            checking = false
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: Store
    @Environment(\.dismiss) private var dismiss
    @State private var newKey = ""
    @State private var hasKey = !APIKey.load().isEmpty
    @State private var status = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent("This month", value: Money.text(store.spentThisMonth))
                    Picker("Warn me after", selection: $store.warnAt) {
                        Text("Never").tag(0.0)
                        ForEach([1.0, 5, 10, 20, 50], id: \.self) { Text("$\(Int($0))").tag($0) }
                    }
                    Link("Balance and top-ups", destination: URL(string: "https://platform.claude.com/settings/billing")!)
                } header: {
                    Text("Spending")
                } footer: {
                    Text("An estimate of what this app has used. It can't see your balance, so check the Console for exact figures. Set a spend limit there too.")
                }

                Section {
                    Picker("Open in", selection: $store.claudeAppMode) {
                        Text("Chat").tag("chat")
                        Text("Claude Code").tag("code")
                    }
                } header: {
                    Text("Claude app")
                } footer: {
                    Text("Uses your Claude plan, not API credits. Claude Code needs a plan that includes it.")
                }

                Section("Which Claude (API)") {
                    ForEach(ClaudeModel.allCases) { model in
                        Button {
                            store.model = model
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(model.name).font(.headline).foregroundStyle(.primary)
                                    Text(model.blurb).font(.subheadline).foregroundStyle(.secondary)
                                    Text(model.priceText).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if store.model == model {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section("API key") {
                    if hasKey { Label("A key is saved", systemImage: "lock.fill") }
                    SecureField(hasKey ? "Paste a new key to replace it" : "Paste your Claude API key", text: $newKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Check and save") { save() }
                        .disabled(newKey.isEmpty)
                    if hasKey {
                        Button("Remove key", role: .destructive) {
                            APIKey.save("")
                            hasKey = false
                        }
                    }
                    if !status.isEmpty { Text(status).font(.footnote) }
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func save() {
        let value = newKey.trimmingCharacters(in: .whitespacesAndNewlines)
        status = "Checking..."
        Task {
            do {
                try await Claude.check(key: value)
                APIKey.save(value)
                hasKey = true
                newKey = ""
                status = "Key saved."
            } catch {
                status = error.localizedDescription
            }
        }
    }
}

struct PlanEditor: View {
    @State var text: String
    let save: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .padding(12)
                .navigationTitle("Edit the plan")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") {
                            save(text)
                            dismiss()
                        }
                    }
                }
        }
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
                .navigationTitle("Your app")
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
