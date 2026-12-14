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
    /// Set when a prompt is too long to fill in, so it has to be pasted.
    @Published var pasteNeeded: URL?
    /// "chat" or "code": which part of the Claude app to open.
    @Published var claudeAppMode = "chat" { didSet { defaults.set(claudeAppMode, forKey: "claudeAppMode") } }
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
        claudeAppMode = defaults.string(forKey: "claudeAppMode") ?? "chat"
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
                    user: tagged("plan", plan.text) + "\n\n" + tagged("change", text), effort: "low")
            } else {
                makePlan(id)
            }
        }
    }

    private func makePlan(_ id: UUID) {
        guard let project = project(id) else { return }
        let said = project.turns.filter { $0.kind == .you }.map(\.text).joined(separator: "\n")
        run(id, kind: .plan, system: Prompts.planner, user: tagged("request", said), effort: "low")
    }

    private func makeBuild(_ id: UUID) {
        guard let project = project(id), let plan = project.plan else { return }
        var parts = [tagged("plan", plan.text)]
        if let build = project.build {
            parts.append(tagged("current_version", build.text))
            let changes = project.waitingChanges
            if !changes.isEmpty { parts.append(tagged("changes", list(changes))) }
        }
        let user = parts.joined(separator: "\n\n")
        run(id, kind: .build, system: Prompts.coder, user: user, effort: "medium")
    }

    // MARK: The Claude app (uses your Claude plan, not API credits)

    /// Saves a new project and hands it straight to the Claude app.
    func startInClaudeApp(idea: String) {
        let project = Project(turns: [Turn(kind: .you, text: idea)])
        projects.insert(project, at: 0)
        save()
        path = [project.id]
        openClaudeApp(project.id)
    }

    func openClaudeApp(_ id: UUID, adding request: String = "") {
        if !request.isEmpty { change(id) { $0.turns.append(Turn(kind: .you, text: request)) } }
        guard let project = project(id) else { return }
        let prompt = handoffPrompt(project)

        // Always copied as well, in case the app doesn't fill it in.
        UIPasteboard.general.string = prompt
        let base = claudeAppMode == "code" ? "https://claude.ai/code/new" : "https://claude.ai/new"
        var link = URLComponents(string: base)!
        link.queryItems = [URLQueryItem(name: "q", value: prompt)]
        if let url = link.url, url.absoluteString.count <= 8000 {
            UIApplication.shared.open(url)
        } else {
            pasteNeeded = URL(string: base)
        }
    }

    /// The same translation as "Plan it", done by Claude inside its own app.
    private func handoffPrompt(_ project: Project) -> String {
        let said = project.turns.filter { $0.kind == .you }.map(\.text)

        if project.plan == nil && project.build == nil {
            return Prompts.handoffPlanFirst + "\n\n" + tagged("request", said.joined(separator: "\n"))
        }

        var parts = [Prompts.handoffBuild]
        // The original words keep details and purpose that a short plan can lose.
        parts.append(tagged("request", project.idea))
        if let plan = project.plan { parts.append(tagged("plan", plan.text)) }

        // Requests made after whatever the text above already covers.
        if let covered = project.build ?? project.plan, let index = project.turns.firstIndex(of: covered) {
            if let build = project.build { parts.append(tagged("current_version", build.text)) }
            let changes = project.turns[(index + 1)...].filter { $0.kind == .you }.map(\.text)
            if !changes.isEmpty { parts.append(tagged("changes", list(changes))) }
        }
        return parts.joined(separator: "\n\n")
    }

    /// Tags show Claude where each piece of material starts and ends.
    private func tagged(_ name: String, _ text: String) -> String {
        "<\(name)>\n\(text)\n</\(name)>"
    }

    private func list(_ items: [String]) -> String {
        "- " + items.joined(separator: "\n- ")
    }

    /// Brings an answer back from the Claude app so it can be previewed and kept.
    func paste(_ text: String, into id: UUID) {
        var reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else { return }
        // Copying just a code block leaves off the fence, so put it back for web pages.
        let start = reply.prefix(200).lowercased()
        if start.hasPrefix("<!doctype html") || start.hasPrefix("<html") {
            reply = "```html index.html\n\(reply)\n```"
        }
        failure = nil
        change(id) { $0.turns.append(Turn(kind: .build, text: reply)) }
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
    private static let planFormat = """
    Use these headings, each on its own line: Goal, What it's for, Features, Look and feel, \
    Done when, My guesses, Questions for you. Use short lines starting with "- " and no other markdown.
    Keep every detail the person gave and invent no extra features. Under What it's for, say who \
    will use it and why, only as far as they said; leave the heading out if they didn't.
    Put small assumptions under My guesses. Use Questions for you only when the answer would \
    change what gets built: ask at most two, each with the answer you would pick. Leave that \
    heading out when nothing important is unclear.
    """

    private static let buildRules = """
    Give every file in full inside a fenced code block whose opening line is the language and then \
    the file name, for example ```html index.html
    For web apps, use one self-contained index.html that works well on a phone, with no external \
    libraries unless asked, so it can be previewed straight away. Start with one or two plain \
    sentences saying what you made and finish with short steps to use it. When changing a current \
    version, return every file in full again, keeping what already works.
    """

    static let planner = """
    You turn someone's rough idea into a short, precise build plan that a coding assistant can \
    follow. The idea is inside request tags. It was typed or spoken on a phone, so fix obvious \
    speech-to-text mistakes; where they correct themselves, the latest wording wins. They will \
    read and edit your plan before anything is built, so reply with only the plan.
    """ + "\n" + planFormat

    static let reviser = """
    You update a build plan. The plan is inside plan tags and the person's latest message, typed \
    or spoken, is inside change tags. The message may ask for a change or answer one of your \
    questions. Apply it, remove any question it answers, keep everything else, and reply with \
    only the full updated plan.
    """ + "\n" + planFormat

    static let coder = """
    You are an expert software engineer. Build what the plan inside plan tags describes. If there \
    are current_version tags, that is what you built before: apply the requests inside changes tags \
    to it. Where the plan still has open questions, go with the answer it suggests.
    """ + "\n" + buildRules

    static let handoffPlanFirst = """
    I want to build something. My rough idea is inside the request tags. I typed or spoke it on my \
    phone, so fix obvious speech-to-text mistakes; where I correct myself, the latest wording wins.

    Don't write any code yet. First turn it into a short plan so I can check you understood me. \
    Then stop and wait for my OK or changes.
    """ + "\n" + planFormat + "\n\n" + """
    Once I say OK, build it like this. Put the code in your reply itself, not in an artifact, \
    because I will copy it into another app.
    """ + "\n" + buildRules

    static let handoffBuild = """
    Please build this for me. My original words are inside request tags and the agreed plan, if \
    any, is inside plan tags; the plan wins where they differ. If there are current_version tags, \
    apply the requests inside changes tags to that version. If something important is unclear, ask \
    me before building. Put the code in your reply itself, not in an artifact, because I will copy \
    it into another app.
    """ + "\n" + buildRules
}
