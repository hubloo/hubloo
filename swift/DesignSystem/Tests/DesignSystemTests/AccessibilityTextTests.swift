import Foundation
import Testing

@testable import DesignSystem

@Suite struct AccessibilityTextTests {
    @Test func aDiffIsReadInLines() {
        #expect(AccessibilityText.diff(added: 48, removed: 1) == "48 lignes ajoutées, 1 ligne supprimée")
        #expect(AccessibilityText.diff(added: 0, removed: 3) == "3 lignes supprimées")
        #expect(AccessibilityText.diff(added: 0, removed: 0) == nil)
    }

    @Test(arguments: [
        ("2m", "il y a 2 minutes"), ("1m", "il y a 1 minute"), ("4h", "il y a 4 heures"), ("3j", "il y a 3 jours"),
        ("2 sem.", "il y a 2 semaines"), ("1 sem.", "il y a 1 semaine"), ("hier", "hier"),
    ])
    func anAgeIsReadInWords(compact: String, spoken: String) {
        #expect(AccessibilityText.age(compact) == spoken)
    }

    @Test func aSessionSaysWhatItsIconsShow() {
        let session = SessionSummary(
            id: "1", project: "api", title: "Auth en middleware", branch: "feat/auth", age: "2m", status: .unread,
            pullRequest: .open, added: 48, removed: 24)
        #expect(
            AccessibilityText.session(session)
                == "Auth en middleware, projet api, branche feat/auth, Non lu, pull request ouverte, "
                + "48 lignes ajoutées, 24 lignes supprimées, il y a 2 minutes")
        #expect(
            AccessibilityText.session(session, showsProject: false)
                == "Auth en middleware, branche feat/auth, Non lu, pull request ouverte, "
                + "48 lignes ajoutées, 24 lignes supprimées, il y a 2 minutes")
    }

    @Test func aQuietSessionSaysItsTitleAndAgeOnly() {
        let session = SessionSummary(id: "1", title: "Vérif disque", age: "5h")
        #expect(AccessibilityText.session(session) == "Vérif disque, il y a 5 heures")
    }

    @Test func everyStateOfASessionHasAName() {
        for status in ActivityStatus.allCases {
            let session = SessionSummary(id: "1", title: "t", age: "1m", status: status)
            #expect(AccessibilityText.session(session).contains(status.label))
        }
    }

    @Test func aProjectSaysItsCountsAndLocalWithoutRemote() {
        let project = ProjectSummary(
            id: "1", name: "api", branch: "main", age: "1h", status: .working, sessionCount: 1, pullRequestCount: 2)
        #expect(
            AccessibilityText.project(project)
                == "api, branche main, local, En cours, 1 session, 2 pull requests ouvertes, il y a 1 heure")
    }

    @Test func aToolRowSaysItsKindSubjectAndOutcome() {
        let command = ToolRowContent(kind: .command, subject: "npm test", mono: true, result: .failed)
        #expect(AccessibilityText.tool(command) == "Commande, npm test, Échec")
        let search = ToolRowContent(kind: .search, subject: "authenticate", count: "14")
        #expect(AccessibilityText.tool(search) == "Recherche, authenticate, 14")
        let skill = ToolRowContent(kind: .skill, verb: "Skill", subject: "review", result: .running)
        #expect(AccessibilityText.tool(skill) == "Skill, Skill review, En cours")
    }

    @Test func everyKindOfToolHasAName() {
        let titles = ToolKind.allCases.map(\.title)
        #expect(Set(titles).count == titles.count)
        #expect(!titles.contains(""))
    }

    @Test func theContextSaysItsShareAndDuration() {
        #expect(AccessibilityText.context(fraction: 0.42, duration: nil) == "Contexte utilisé 42\u{202F}%")
        #expect(
            AccessibilityText.context(fraction: 0.42, duration: 12 * 60)
                == "Contexte utilisé 42\u{202F}%, durée 12 min")
    }

    @Test func aFileAndAnAgentSayWhatTheirLineShows() {
        #expect(
            AccessibilityText.file(path: "src/a.ts", tag: "nouveau", added: 3, removed: 0)
                == "Fichier src/a.ts, nouveau, 3 lignes ajoutées")
        let agent = SubagentSummary(id: "a", name: "Explore", task: "lit le code", status: .done)
        #expect(AccessibilityText.agent(agent) == "Explore, Terminé, lit le code")
    }

    @Test func foldsAndBoxesSayTheirState() {
        #expect(AccessibilityText.expanded(true) == "Déplié")
        #expect(AccessibilityText.expanded(false) == "Replié")
        #expect(AccessibilityText.checkbox(true) == "Coché")
        #expect(AccessibilityText.checkbox(false) == "Non coché")
    }
}
