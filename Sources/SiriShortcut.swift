import AppIntents

@MainActor
final class Launcher: ObservableObject {
    static let shared = Launcher()
    @Published var dictate = false
}

/// Lets you say "Hey Siri, new VibePrompt idea".
struct NewIdeaIntent: AppIntent {
    static var title: LocalizedStringResource = "New idea"
    static var openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        Launcher.shared.dictate = true
        return .result()
    }
}

struct VibeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: NewIdeaIntent(),
                    phrases: ["New \(.applicationName) idea", "Start \(.applicationName)"],
                    shortTitle: "New idea",
                    systemImageName: "mic.fill")
    }
}
