import SwiftUI

/// One project, shown as a conversation: your idea, the plan, then the build.
struct ProjectView: View {
    let projectID: UUID

    @EnvironmentObject private var store: Store
    @State private var change = ""
    @State private var editing: Turn?
    @State private var preview: HTMLPage?

    private var project: Project? { store.project(projectID) }
    private var running: Store.Running? {
        store.running?.projectID == projectID ? store.running : nil
    }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(spacing: 16) {
                    if let project {
                        Steps(current: project.build != nil ? 3 : project.plan != nil ? 2 : 1)
                        ForEach(project.turns) { turn in
                            view(for: turn).id(turn.id)
                        }
                        if let running { WorkingCard(running: running) { store.stop() } }
                        if let failure = store.failure, failure.projectID == projectID {
                            FailureCard(failure: failure)
                        }
                        nextStep(project)
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .padding(16)
            }
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: project?.turns.count) { _, _ in
                // Land on the top of the newest reply so it reads from the start.
                if let last = project?.turns.last {
                    withAnimation { scroll.scrollTo(last.id, anchor: .top) }
                }
            }
            .onChange(of: running != nil) { _, working in
                if working { withAnimation { scroll.scrollTo("end", anchor: .bottom) } }
            }
        }
        .background(Theme.background)
        .safeAreaInset(edge: .bottom) {
            Composer(placeholder: "Ask for a change...", sendLabel: "Send", text: $change,
                     openInClaude: { said in
                         change = ""
                         store.openClaudeApp(projectID, adding: said)
                     }) { said in
                store.ask(said, in: projectID) { change = "" }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            // Stops the conversation showing through underneath the box.
            .background(Theme.background)
        }
        .navigationTitle(project?.title ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { turn in
            PlanEditor(text: turn.text) { store.edit(turn: turn.id, in: projectID, text: $0) }
        }
        .sheet(item: $preview) { PreviewSheet(page: $0) }
    }

    @ViewBuilder
    private func view(for turn: Turn) -> some View {
        switch turn.kind {
        case .you:
            Text(turn.text)
                .padding(14)
                .foregroundStyle(Theme.onAccent)
                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 40)
        case .plan:
            PlanCard(turn: turn, canEdit: turn.id == project?.plan?.id && project?.build == nil) {
                editing = turn
            }
        case .build:
            BuildCard(turn: turn) { preview = HTMLPage(html: $0) }
        }
    }

    /// Exactly one big button, for whatever comes next.
    @ViewBuilder
    private func nextStep(_ project: Project) -> some View {
        if !store.busy {
            if project.plan == nil {
                Button("Make the plan", systemImage: "list.bullet.clipboard") { store.next(projectID) }
                    .buttonStyle(BigButtonStyle())
            } else if project.build == nil {
                Button("Build it", systemImage: "hammer.fill") { store.next(projectID) }
                    .buttonStyle(BigButtonStyle())
                Text("Or ask for a change to the plan first.")
                    .font(.footnote).foregroundStyle(.secondary)
            } else if !project.waitingChanges.isEmpty {
                Button("Apply my change", systemImage: "arrow.clockwise") { store.next(projectID) }
                    .buttonStyle(BigButtonStyle())
            }

            VStack(spacing: 10) {
                Button(project.build == nil ? "Build in the Claude app" : "Continue in the Claude app",
                       systemImage: "arrow.up.forward.app") {
                    store.openClaudeApp(projectID)
                }
                .buttonStyle(PillStyle())

                HStack {
                    Text("Copied Claude's answer?").font(.footnote).foregroundStyle(.secondary)
                    PasteButton(payloadType: String.self) { strings in
                        Task { @MainActor in store.paste(strings.joined(separator: "\n"), into: projectID) }
                    }
                    .buttonBorderShape(.capsule)
                }
            }
        }
    }
}

/// Idea, Plan, Build.
struct Steps: View {
    let current: Int

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(["Idea", "Plan", "Build"].enumerated()), id: \.offset) { index, name in
                let done = index < current
                VStack(spacing: 6) {
                    Capsule()
                        .fill(done ? Theme.accent : Theme.soft)
                        .frame(height: 6)
                    Text(name)
                        .font(.caption.weight(done ? .bold : .regular))
                        .foregroundStyle(done ? .primary : .secondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Step \(current) of 3")
    }
}

struct CostLine: View {
    let turn: Turn

    var body: some View {
        if turn.kind == .build && turn.cost == nil {
            Text("From the Claude app")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else if let cost = turn.cost, let model = turn.model {
            Text("\(model.name) · \(cost < 0.01 ? "" : "about ")\(Money.text(cost))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

struct PlanCard: View {
    let turn: Turn
    let canEdit: Bool
    let edit: () -> Void

    private let headings = ["Goal", "What it's for", "Features", "Look and feel", "Done when", "My guesses", "Questions for you"]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("The plan", systemImage: "list.bullet.clipboard")
                    .font(.title3.bold())
                Spacer()
                if canEdit {
                    Button("Edit", systemImage: "pencil", action: edit)
                        .buttonStyle(PillStyle())
                }
            }
            ForEach(Array(turn.text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, line in
                let name = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*: "))
                    .replacingOccurrences(of: "\u{2019}", with: "'")
                if headings.contains(name) {
                    Text(name)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(Theme.accent)
                        .padding(.top, 8)
                } else if !name.isEmpty {
                    Text(line).font(.callout)
                }
            }
            CostLine(turn: turn).padding(.top, 8)
        }
        .textSelection(.enabled)
        .card()
    }
}

struct BuildCard: View {
    let turn: Turn
    let preview: (String) -> Void

    var body: some View {
        let segments = Segment.parse(turn.text)
        VStack(alignment: .leading, spacing: 12) {
            Label(turn.complete ? "Your build" : "Unfinished build",
                  systemImage: turn.complete ? "checkmark.seal.fill" : "exclamationmark.triangle")
                .font(.title3.bold())

            if turn.complete, let page = segments.first(where: \.isWebPage) {
                Button("Try it now", systemImage: "play.fill") { preview(page.text) }
                    .buttonStyle(BigButtonStyle())
            }

            ForEach(segments) { segment in
                if segment.isCode {
                    FileCard(segment: segment)
                } else {
                    Text(.init(segment.text)).font(.callout).textSelection(.enabled)
                }
            }
            CostLine(turn: turn)
        }
        .card()
    }
}

struct FileCard: View {
    let segment: Segment
    @State private var open = false
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                open.toggle()
            } label: {
                HStack {
                    Image(systemName: "doc.text.fill").foregroundStyle(Theme.accent)
                    VStack(alignment: .leading) {
                        Text(segment.name).font(.subheadline.weight(.semibold)).lineLimit(1)
                        Text("\(segment.lineCount) lines").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: open ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if open {
                ScrollView([.horizontal, .vertical]) {
                    Text(segment.text)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize()
                        .padding(8)
                }
                .frame(maxHeight: 280)
            }

            HStack {
                Button(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = segment.text
                    copied = true
                }
                .buttonStyle(PillStyle())

                if let url = segment.file() {
                    ShareLink(item: url) { Label("Save or share", systemImage: "square.and.arrow.up") }
                        .buttonStyle(PillStyle())
                }
            }
        }
        .padding(12)
        .background(Theme.code, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct WorkingCard: View {
    let running: Store.Running
    let stop: () -> Void

    private var tail: String {
        running.text.components(separatedBy: "\n").suffix(5).joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ProgressView()
                Text(running.kind == .plan ? "Writing your plan..." : "Building it...")
                    .font(.headline)
                Spacer()
                Button("Stop", action: stop).buttonStyle(PillStyle())
            }
            if running.text.isEmpty {
                Text("Thinking it through").font(.footnote).foregroundStyle(.secondary)
            } else {
                Text(tail)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(5)
                Text("\(running.text.components(separatedBy: "\n").count) lines so far")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .card()
    }
}

struct FailureCard: View {
    let failure: Store.Failure
    @EnvironmentObject private var store: Store

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(failure.needsCredit ? "Credits needed" : "That didn't work",
                  systemImage: failure.needsCredit ? "creditcard" : "exclamationmark.circle")
                .font(.headline)
            Text(failure.message).font(.callout)
            if failure.needsCredit {
                Link("Add credits", destination: URL(string: "https://platform.claude.com/settings/billing")!)
                    .buttonStyle(PillStyle())
            } else {
                Button("Open Settings") { store.showSettings = true }
                    .buttonStyle(PillStyle())
            }
        }
        .card()
    }
}

/// A piece of a reply: either plain words or one file of code.
struct Segment: Identifiable {
    let id: Int
    let isCode: Bool
    var language = ""
    var fileName = ""
    let text: String

    var name: String { fileName.isEmpty ? (language.isEmpty ? "Code" : "\(language) code") : fileName }
    var lineCount: Int { text.components(separatedBy: "\n").count }
    var isWebPage: Bool {
        isCode && (language.lowercased() == "html" || text.lowercased().contains("<!doctype html"))
    }

    /// Writes the code to a temporary file so it can be saved or shared with its real name.
    func file() -> URL? {
        let safe = (fileName as NSString).lastPathComponent
        guard !safe.isEmpty, safe != "..", safe != "." else { return nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe)
        do {
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    static func parse(_ source: String) -> [Segment] {
        var result: [Segment] = []
        var lines: [String] = []
        var info: [String]?

        func flush() {
            let text = lines.joined(separator: "\n")
            lines = []
            if let info {
                result.append(Segment(id: result.count, isCode: true,
                                      language: info.first ?? "",
                                      fileName: info.dropFirst().joined(separator: " "),
                                      text: text))
            } else if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(Segment(id: result.count, isCode: false,
                                      text: text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
        }

        for line in source.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if info == nil, trimmed.hasPrefix("```") {
                flush()
                info = trimmed.dropFirst(3).split(separator: " ").map(String.init)
            } else if info != nil, trimmed == "```" {
                flush()
                info = nil
            } else {
                lines.append(line)
            }
        }
        flush()
        return result
    }
}
