import Foundation
import UIKit

struct Project: Identifiable, Codable {
    var id = UUID()
    var updated = Date()
    var idea = ""
    var prompt = ""
    var result = ""
    var link: URL?

    var title: String {
        let line = idea.split(separator: "\n").first.map(String.init) ?? ""
        return line.isEmpty ? "Untitled" : String(line.prefix(60))
    }
}

@MainActor
final class Store: ObservableObject {
    /// The work in progress. Saved as you type, so nothing is lost if iOS closes the app.
    @Published var current = Project() { didSet { save() } }
    @Published var history: [Project] = [] { didSet { save() } }
    @Published var busy = false
    @Published var error: String?

    private struct Saved: Codable {
        var current: Project
        var history: [Project]
    }

    private let file = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("projects.json")
    private var loaded = false

    init() {
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            current = saved.current
            history = saved.history
        }
        loaded = true
    }

    private func save() {
        guard loaded,
              let data = try? JSONEncoder().encode(Saved(current: current, history: history)) else { return }
        try? data.write(to: file, options: .atomic)
    }

    /// Puts the current project at the top of history.
    func archive() {
        guard !current.idea.isEmpty || !current.prompt.isEmpty else { return }
        current.updated = Date()
        history.removeAll { $0.id == current.id }
        history.insert(current, at: 0)
    }

    func newProject() {
        archive()
        current = Project()
        error = nil
    }

    func open(_ project: Project) {
        guard project.id != current.id else { return }
        archive()
        current = project
        error = nil
    }

    /// Runs one AI request, keeping the screen awake while it works.
    func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            do {
                try await work()
                archive()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
            UIApplication.shared.isIdleTimerDisabled = false
        }
    }
}
