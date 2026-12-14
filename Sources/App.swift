import SwiftUI

@main
struct VibePromptApp: App {
    @StateObject private var store = Store()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .tint(Theme.accent)
                .fontDesign(.rounded)
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: Store
    @ObservedObject private var launcher = Launcher.shared

    var body: some View {
        Group {
            if store.showWelcome {
                WelcomeView()
            } else {
                NavigationStack(path: $store.path) {
                    HomeView()
                        .navigationDestination(for: UUID.self) { ProjectView(projectID: $0) }
                }
            }
        }
        .sheet(isPresented: $store.showSettings) {
            SettingsView().tint(Theme.accent).fontDesign(.rounded)
        }
        .alert("Over your monthly warning", isPresented: Binding(
            get: { store.pending != nil },
            set: { if !$0 { store.pending = nil } }
        ), presenting: store.pending) { action in
            Button("Spend more") { action.run() }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("You've used about \(Money.text(store.spentThisMonth)) of Claude API credits this month. Carry on?")
        }
        .alert("Paste it into Claude", isPresented: Binding(
            get: { store.pasteNeeded != nil },
            set: { if !$0 { store.pasteNeeded = nil } }
        ), presenting: store.pasteNeeded) { url in
            Button("Open Claude") { UIApplication.shared.open(url) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("This one is too long to fill in for you. It's copied, so paste it into the message box.")
        }
        // "Hey Siri, new VibePrompt idea" always lands on the home screen.
        .onChange(of: launcher.dictate, initial: true) { _, wanted in
            if wanted { store.path = [] }
        }
    }
}
