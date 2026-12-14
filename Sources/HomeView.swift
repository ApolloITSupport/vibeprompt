import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var store: Store
    @State private var idea = ""

    private struct Starter: Identifiable {
        let name: String
        let icon: String
        let text: String
        var id: String { name }
    }

    private let starters = [
        Starter(name: "Web app", icon: "globe", text: "A web app that works on my phone. It should "),
        Starter(name: "iPhone app", icon: "iphone", text: "A SwiftUI iPhone app that "),
        Starter(name: "Script", icon: "terminal", text: "A PowerShell script that "),
        Starter(name: "Fix a bug", icon: "ladybug", text: "Fix this bug. What happens: \nWhat should happen: \nCode or error: ")
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("What shall we make?")
                        .font(.largeTitle.bold())
                    Text("Say it or type it. Rough is fine.")
                        .foregroundStyle(.secondary)
                }

                Composer(placeholder: "A tip splitter for nights out...", sendLabel: "Plan it",
                         text: $idea, lines: 3...10, listenForSiri: true,
                         openInClaude: { said in
                             idea = ""
                             store.startInClaudeApp(idea: said)
                         }) { said in
                    store.start(idea: said) { idea = "" }
                }

                Text("**Plan it** uses API credits. **Claude app** uses your Claude plan.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .padding(.top, -12)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible())], spacing: 12) {
                    ForEach(starters) { starter in
                        Button {
                            idea = starter.text + idea
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: starter.icon)
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 34, height: 34)
                                    .background(Theme.soft, in: Circle())
                                Text(starter.name)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                            }
                            .card(padding: 12)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !store.projects.isEmpty {
                    Text("Your projects").font(.title3.bold())
                    ForEach(store.projects) { project in
                        NavigationLink(value: project.id) { row(project) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Delete", systemImage: "trash", role: .destructive) {
                                    store.delete(project.id)
                                }
                            }
                    }
                }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Theme.background)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    store.showSettings = true
                } label: {
                    HStack(spacing: 6) {
                        Text("\(Money.text(store.spentThisMonth)) this month")
                            .font(.footnote.weight(.semibold))
                        Image(systemName: "gearshape.fill")
                    }
                }
                .accessibilityLabel("Settings and spending")
            }
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ project: Project) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(project.title)
                    .font(.headline)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(status(project)) · \(project.updated.formatted(.relative(presentation: .named)))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .card()
    }

    private func status(_ project: Project) -> String {
        if store.running?.projectID == project.id { return "Working" }
        if project.build != nil { return "Built" }
        if project.plan != nil { return "Plan ready" }
        return "Idea"
    }
}
