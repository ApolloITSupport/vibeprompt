import Foundation
import UIKit

struct Turn: Identifiable, Codable, Equatable {
    enum Kind: String, Codable { case you, plan, build }
    var id = UUID()
    var kind: Kind
    var text: String
    var cost: Double?
    var model: ClaudeModel?
    /// False when a reply was stopped or cut off.
    var complete = true
}

struct Project: Identifiable, Codable {
    var id = UUID()
    var updated = Date()
    var turns: [Turn] = []

    var idea: String { turns.first?.text ?? "" }
    var title: String {
        let line = idea.split(separator: "\n").first.map(String.init) ?? "New idea"
        return String(line.prefix(60))
    }
    var plan: Turn? { turns.last { $0.kind == .plan && $0.complete } }
    var build: Turn? { turns.last { $0.kind == .build && $0.complete } }

    /// Change requests that the latest build doesn't include yet.
    var waitingChanges: [String] {
        guard let build, let index = turns.firstIndex(of: build) else { return [] }
        return turns[(index + 1)...].filter { $0.kind == .you }.map(\.text)
    }
}

@MainActor
final class Store: ObservableObject {
    struct Running {
        let projectID: UUID
        let kind: Turn.Kind
        var text = ""
    }

    struct Failure {
        let projectID: UUID
        let message: String
        let needsCredit: Bool
    }

    struct Pending {
        let run: @MainActor () -> Void
    }

    @Published var projects: [Project] = []
    @Published var path: [UUID] = []
    @Published var running: Running?
    @Published var failure: Failure?
    @Published var pending: Pending?
    @Published var showSettings = false
    @Published var showWelcome = false
    @Published private(set) var spentThisMonth = 0.0

    @Published var model: ClaudeModel = .sonnet { didSet { defaults.set(model.rawValue, forKey: "model") } }
    /// Ask before spending once the month passes this many dollars. 0 turns it off.
    @Published var warnAt = 5.0 { didSet { defaults.set(warnAt, forKey: "warnAt") } }

    private let defaults = UserDefaults.standard
    private var task: Task<Void, Never>?
    private var persists = true
    private let file = FileManager.default
        .urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("projects-v2.json")

    init() {
        if let data = try? Data(contentsOf: file),
           let saved = try? JSONDecoder().decode([Project].self, from: data) {
            projects = saved
        }
        model = ClaudeModel(rawValue: defaults.string(forKey: "model") ?? "") ?? .sonnet
        warnAt = defaults.object(forKey: "warnAt") as? Double ?? 5
        spentThisMonth = defaults.double(forKey: monthKey)
        showWelcome = APIKey.load().isEmpty
        #if targetEnvironment(simulator)
        if let screen = defaults.string(forKey: "demo") {
            persists = false
            Demo.load(screen, into: self)
        }
        #endif
    }

    var busy: Bool { running != nil }

    private var monthKey: String {
        let parts = Calendar.current.dateComponents([.year, .month], from: Date())
        return "spent-\(parts.year ?? 0)-\(parts.month ?? 0)"
    }

    private func record(_ cost: Double) {
        let total = defaults.double(forKey: monthKey) + cost
        defaults.set(total, forKey: monthKey)
        spentThisMonth = total
    }

    private func save() {
        guard persists, let data = try? JSONEncoder().encode(projects) else { return }
        try? data.write(to: file, options: .atomic)
    }

    func project(_ id: UUID) -> Project? { projects.first { $0.id == id } }

    private func change(_ id: UUID, _ edit: (inout Project) -> Void) {
        guard let index = projects.firstIndex(where: { $0.id == id }) else { return }
        edit(&projects[index])
        projects[index].updated = Date()
        projects.sort { $0.updated > $1.updated }
        save()
    }

    func delete(_ id: UUID) {
        if running?.projectID == id { stop() }
        projects.removeAll { $0.id == id }
        save()
    }

    func edit(turn: UUID, in project: UUID, text: String) {
        change(project) { p in
            if let index = p.turns.firstIndex(where: { $0.id == turn }) { p.turns[index].text = text }
        }
    }

    // MARK: Spending

    /// Every request goes through here first.
    private func spend(_ action: @escaping @MainActor () -> Void) {
        if busy { return }
        if APIKey.load().isEmpty {
            showSettings = true
        } else if warnAt > 0 && spentThisMonth >= warnAt {
            pending = Pending(run: action)
        } else {
            action()
        }
    }

    // MARK: The three steps

    func start(idea: String, accepted: @escaping @MainActor () -> Void) {
        spend { [self] in
            let project = Project(turns: [Turn(kind: .you, text: idea)])
            projects.insert(project, at: 0)
            save()
            path = [project.id]
            accepted()
            makePlan(project.id)
        }
    }

    func next(_ id: UUID) {
        spend { [self] in
            guard let project = project(id) else { return }
            if project.plan == nil { makePlan(id) } else { makeBuild(id) }
        }
    }

    /// Before the first build a change rewrites the plan; after it, the app itself.
    func ask(_ text: String, in id: UUID, accepted: @escaping @MainActor () -> Void) {
        spend { [self] in
            guard let before = project(id) else { return }
            change(id) { $0.turns.append(Turn(kind: .you, text: text)) }
            accepted()
            if before.build != nil {
                makeBuild(id)
            } else if let plan = before.plan {
                run(id, kind: .plan, system: Prompts.reviser,
                    user: "CURRENT PLAN:\n\(plan.text)\n\nCHANGE:\n\(text)", effort: "low")
            } else {
                makePlan(id)
            }
        }
    }

    private func makePlan(_ id: UUID) {
        guard let project = project(id) else { return }
        let said = project.turns.filter { $0.kind == .you }.map(\.text).joined(separator: "\n")
        run(id, kind: .plan, system: Prompts.planner, user: said, effort: "low")
    }

    private func makeBuild(_ id: UUID) {
        guard let project = project(id), let plan = project.plan else { return }
        var user = plan.text
        if let build = project.build {
            user += "\n\nCURRENT VERSION:\n\(build.text)"
            let changes = project.waitingChanges
            if !changes.isEmpty {
                user += "\n\nCHANGES TO MAKE (oldest first):\n- " + changes.joined(separator: "\n- ")
            }
        }
        run(id, kind: .build, system: Prompts.coder, user: user, effort: "medium")
    }

    // MARK: Running

    private func run(_ id: UUID, kind: Turn.Kind, system: String, user: String, effort: String) {
        let model = self.model
        failure = nil
        running = Running(projectID: id, kind: kind)
        UIApplication.shared.isIdleTimerDisabled = true
        // Gives a reply a little time to finish if you switch apps.
        let background = UIApplication.shared.beginBackgroundTask()

        task = Task { [self] in
            var text = ""
            var cost = 0.0
            var shown = Date.distantPast
            var complete = false
            do {
                let stopReason = try await Claude.stream(
                    model: model, system: system, user: user, effort: effort,
                    onText: { piece in
                        text += piece
                        // Redrawing a few times a second is plenty.
                        if Date().timeIntervalSince(shown) > 0.15 {
                            running?.text = text
                            shown = Date()
                        }
                    },
                    onUsage: { input, output in cost = model.cost(input: input, output: output) })
                switch stopReason {
                case "refusal":
                    failure = Failure(projectID: id, message: "Claude declined this one. Try wording it differently.", needsCredit: false)
                    text = ""
                case "max_tokens":
                    text += "\n\n(Cut off: the reply hit the length limit.)"
                default:
                    complete = true
                }
            } catch {
                if !Task.isCancelled {
                    failure = Failure(projectID: id, message: error.localizedDescription,
                                      needsCredit: (error as? ClaudeError)?.needsCredit ?? false)
                }
            }
            record(cost)
            if !text.isEmpty {
                change(id) { $0.turns.append(Turn(kind: kind, text: text, cost: cost, model: model, complete: complete)) }
            }
            running = nil
            task = nil
            UIApplication.shared.isIdleTimerDisabled = false
            UIApplication.shared.endBackgroundTask(background)
        }
    }

    func stop() { task?.cancel() }

    #if targetEnvironment(simulator)
    func showSample(projects: [Project], spent: Double) {
        self.projects = projects
        spentThisMonth = spent
    }
    #endif
}

enum Prompts {
    static let planner = """
    You turn a rough, spoken or typed idea into a short, precise build plan for a coding assistant.
    The text may come from speech-to-text, so fix obvious mis-hearings and self-corrections \
    (the latest correction wins).
    Reply with only the plan, using these headings on their own lines: Goal, Features, \
    Look and feel, Done when, My guesses.
    Use short lines starting with "- ". No other markdown. Keep every detail given, invent no \
    extra features, and put anything you had to assume under My guesses.
    """

    static let reviser = """
    You edit an existing build plan using a change request. Apply the change, keep everything else \
    and the same headings, and reply with only the full revised plan.
    """

    static let coder = """
    You are an expert software engineer building from a plan. Start with one or two plain sentences \
    saying what you made. Then give every file in full inside a fenced code block whose opening line \
    is the language and then the file name, for example ```html index.html
    For web apps, use one self-contained index.html that works well on a phone, with no external \
    libraries unless asked. Finish with short steps to use it. When changing a current version, \
    return every file in full again.
    """
}
