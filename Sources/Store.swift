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
        var parts: [String] = []
        if let build = project.build { parts.append(tagged("current_version", build.text)) }
        parts.append(tagged("plan", plan.text))
        let changes = project.waitingChanges
        if !changes.isEmpty { parts.append(tagged("changes", list(changes))) }
        parts.append(project.build == nil ? "Build this now." : "Update the current version now.")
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

        var parts: [String] = []
        if let build = project.build { parts.append(tagged("current_version", build.text)) }
        // The original words keep details and purpose that a short plan can lose.
        parts.append(tagged("request", project.idea))
        if let plan = project.plan { parts.append(tagged("plan", plan.text)) }

        // Requests made after whatever the material above already covers.
        if let covered = project.build ?? project.plan, let index = project.turns.firstIndex(of: covered) {
            let changes = project.turns[(index + 1)...].filter { $0.kind == .you }.map(\.text)
            if !changes.isEmpty { parts.append(tagged("changes", list(changes))) }
        }
        parts.append(Prompts.handoffBuild)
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

/// Written for Claude, following Anthropic's prompting guide: a clear role, the reason behind
/// each rule, tagged material, worked examples and explicit limits on scope.
enum Prompts {
    private static let planFormat = """
    The plan is a brief for Claude to build from, so make every line concrete enough to act on: \
    "buttons at least thumb-sized" is useful, "nice design" is not. Use these headings, each on \
    its own line, with short lines starting "- " underneath and no other markdown, because the \
    app styles the headings itself:
    Goal
    What it's for (who uses it and why, only if they said)
    Features
    Look and feel (for a script, how it behaves when run)
    Done when (things they can check by trying it)
    My guesses (small assumptions you made)
    Questions for you (only if the answer would change what gets built: at most two, each with \
    the answer you would pick)
    Leave out the bracketed hints, and any heading with nothing to say. Keep every detail they \
    gave and add no features they didn't ask for; if one seems worth having, put it to them as a \
    question.
    """

    private static let examples = """
    <examples>
    <example>
    <request>erm a thing to split the bill, big buttons, no actually huge ones, for after the pub</request>
    Goal
    - Split a bill between friends
    What it's for
    - Settling up after a night at the pub
    Features
    - Enter the total and the number of people
    - Show what each person pays
    Look and feel
    - Huge buttons, usable one-handed
    Done when
    - A total of 60 split 4 ways shows 15 each
    My guesses
    - Amounts are in pounds
    Questions for you
    - Should it add a tip? I'd leave it out
    </example>
    <example>
    <request>power shell script that lists files over a gig in downloads dont delete anything</request>
    Goal
    - List files larger than 1 GB in the Downloads folder
    Features
    - Show each file's name and size, largest first
    Look and feel
    - A readable table in the console
    - Read only: nothing is changed or deleted
    Done when
    - Running it lists the large files and leaves them untouched
    My guesses
    - Includes subfolders
    </example>
    </examples>
    """

    private static let buildRules = """
    <output>
    Give every file in full in a fenced code block whose opening line is the language and then the \
    file name, for example ```html index.html
    Complete files matter because they are copied and run as they are, with no chance to fill in \
    gaps. Start with one or two plain sentences saying what you made and end with short steps to \
    use it.
    </output>
    <web_apps>
    Use one self-contained index.html with no external libraries, so it previews instantly on a \
    phone. Design for touch and narrow screens, and support light and dark mode. Choose a colour \
    palette and type style that suit this particular app, so it doesn't look like a template.
    </web_apps>
    <scope>
    Build what was asked and make it work properly. Leave out extra features, files and docs; if \
    one would help, mention it at the end instead. When updating a current version, keep \
    everything that already works.
    </scope>
    """

    static let planner = """
    You are the planning step of a phone app that turns rough ideas into prompts for Claude. The \
    idea is inside request tags. It was typed or dictated on a phone, so read through \
    speech-to-text mistakes and filler, and where they correct themselves use the latest wording. \
    They will check your plan before anything is built, so reply with the plan only.
    """ + "\n\n" + planFormat + "\n\n" + examples

    static let reviser = """
    You update a build plan that Claude will work from. The plan is inside plan tags and the \
    person's latest typed or dictated message is inside change tags. It may ask for a change or \
    answer one of your questions. Apply it, remove any question it answers, keep everything else \
    and reply with the full updated plan only.
    """ + "\n\n" + planFormat

    static let coder = """
    You are an expert software engineer building from a plan someone has checked on their phone. \
    The plan is inside plan tags. If there are current_version tags, that is what you built \
    before: apply the requests inside changes tags to it. Where the plan still has an open \
    question, go with the answer it suggests and say so.
    """ + "\n\n" + buildRules

    static let handoffPlanFirst = """
    I want to build something. My rough idea is inside the request tags. I typed or dictated it \
    on my phone, so read through speech-to-text mistakes, and where I correct myself use my \
    latest wording.

    First turn it into a short plan so I can check you understood me, then stop and wait for my \
    OK or changes before writing any code.
    """ + "\n\n" + planFormat + "\n\n" + """
    Once I say OK, build it as follows. Put the code in your reply itself rather than an \
    artifact, because I will copy the whole reply into another app that previews it.
    """ + "\n\n" + buildRules

    static let handoffBuild = """
    Please build this. My original words are inside request tags and the plan I checked, if any, \
    is inside plan tags; the plan wins where they differ. If there are current_version tags, \
    apply the requests inside changes tags to that version. If something important is unclear, \
    ask me first. Put the code in your reply itself rather than an artifact, because I will copy \
    the whole reply into another app that previews it.
    """ + "\n\n" + buildRules
}
