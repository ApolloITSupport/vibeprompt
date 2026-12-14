#if targetEnvironment(simulator)
import Foundation

/// Sample screens for the build's screenshots. Not included in the iPhone app.
@MainActor
enum Demo {
    static func load(_ screen: String, into store: Store) {
        let plan = """
        Goal
        - Split a restaurant bill between friends

        What it's for
        - Settling up with friends at the end of a night out

        Features
        - Enter the total and number of people
        - Choose a tip with one tap

        Look and feel
        - Big buttons, easy to use one-handed

        My guesses
        - Amounts are in pounds

        Questions for you
        - Round each share up? I'd say yes
        """
        let build = """
        Here's your tip splitter. Enter the bill, pick a tip and it shows each share.

        ```html index.html
        <!doctype html>
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <h1>Tip splitter</h1>
        ```
        """
        let idea = Turn(kind: .you, text: "A tip splitter for nights out with big buttons")
        let planTurn = Turn(kind: .plan, text: plan, cost: 0.004, model: .sonnet)
        let buildTurn = Turn(kind: .build, text: build, cost: 0.031, model: .sonnet)
        let sample = Project(turns: [idea, planTurn])
        let built = Project(turns: [idea, planTurn, buildTurn])
        let other = Project(updated: Date().addingTimeInterval(-86_400),
                            turns: [Turn(kind: .you, text: "A script that tidies my Downloads folder"), planTurn])

        store.showSample(projects: [sample, other], spent: 0.42)
        store.showWelcome = screen == "welcome"
        switch screen {
        case "plan":
            store.path = [sample.id]
        case "build":
            store.showSample(projects: [built], spent: 0.42)
            store.path = [built.id]
        case "settings":
            store.showSettings = true
        default:
            break
        }
    }
}
#endif
