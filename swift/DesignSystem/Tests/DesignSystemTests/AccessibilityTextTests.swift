import Foundation
import Testing

@testable import DesignSystem

@Suite struct AccessibilityTextTests {
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")

    @Test func aDiffIsReadInLines() {
        #expect(AccessibilityText.diff(added: 48, removed: 1, locale: english) == "48 lines added, 1 line removed")
        #expect(AccessibilityText.diff(added: 0, removed: 3, locale: english) == "3 lines removed")
        #expect(AccessibilityText.diff(added: 0, removed: 0, locale: english) == nil)
        #expect(
            AccessibilityText.diff(added: 48, removed: 1, locale: french) == "48 lignes ajoutées, 1 ligne supprimée")
    }

    @Test(arguments: [
        ("2m", "2 minutes ago"), ("1m", "1 minute ago"), ("4h", "4 hours ago"), ("3d", "3 days ago"),
        ("2w", "2 weeks ago"), ("1w", "1 week ago"), ("3j", "3 days ago"), ("2 sem.", "2 weeks ago"),
        ("yesterday", "yesterday"),
    ])
    func anAgeIsReadInWords(compact: String, spoken: String) {
        #expect(AccessibilityText.age(compact, locale: english) == spoken)
    }

    @Test(arguments: [
        ("2m", "il y a 2 minutes"), ("1m", "il y a 1 minute"), ("4h", "il y a 4 heures"), ("3j", "il y a 3 jours"),
        ("2 sem.", "il y a 2 semaines"), ("1 sem.", "il y a 1 semaine"), ("hier", "hier"),
    ])
    func anAgeIsReadInFrench(compact: String, spoken: String) {
        #expect(AccessibilityText.age(compact, locale: french) == spoken)
    }

    @Test func aSessionSaysWhatItsIconsShow() {
        let session = SessionSummary(
            id: "1", folder: "api", title: "Auth in a middleware", branch: "feat/auth", age: "2m", status: .unread,
            pullRequest: .open, added: 48, removed: 24)
        #expect(
            AccessibilityText.session(session, locale: english)
                == "Auth in a middleware, folder api, branch feat/auth, Unread, open pull request, "
                + "48 lines added, 24 lines removed, 2 minutes ago")
        #expect(
            AccessibilityText.session(session, showsFolder: false, locale: english)
                == "Auth in a middleware, branch feat/auth, Unread, open pull request, "
                + "48 lines added, 24 lines removed, 2 minutes ago")
        #expect(
            AccessibilityText.session(session, locale: french)
                == "Auth in a middleware, dossier api, branche feat/auth, Non lu, pull request ouverte, "
                + "48 lignes ajoutées, 24 lignes supprimées, il y a 2 minutes")
    }

    @Test func aSessionWithoutAFolderSaysNone() {
        let session = SessionSummary(id: "1", title: "Map the kit", age: "5h")
        #expect(AccessibilityText.session(session, locale: english) == "Map the kit, 5 hours ago")
    }

    @Test func aSessionSaysItsFolder() {
        let session = SessionSummary(id: "1", folder: "finder-kit", title: "Map the kit", age: "5h")
        #expect(AccessibilityText.session(session, locale: english) == "Map the kit, folder finder-kit, 5 hours ago")
        #expect(
            AccessibilityText.session(session, locale: french) == "Map the kit, dossier finder-kit, il y a 5 heures")
        #expect(AccessibilityText.session(session, showsFolder: false, locale: english) == "Map the kit, 5 hours ago")
    }

    @Test func aChatOfATaskSaysItsTask() {
        let session = SessionSummary(id: "1", folder: "api", task: "Share a ride › Dev", title: "Routes", age: "5h")
        #expect(
            AccessibilityText.session(session, locale: english) == "Routes, task Share a ride › Dev, 5 hours ago")
        #expect(
            AccessibilityText.session(session, showsFolder: false, locale: french)
                == "Routes, tâche Share a ride › Dev, il y a 5 heures")
    }

    @Test func aSessionOfAGroupSaysSoWhereItShowsApart() {
        let session = SessionSummary(id: "6", title: "Check the disk", age: "5h")
        #expect(
            AccessibilityText.session(session, showsGroup: true, locale: english)
                == "Check the disk, in a group, 5 hours ago")
        #expect(
            AccessibilityText.session(session, showsGroup: true, locale: french)
                == "Check the disk, dans un groupe, il y a 5 heures")
    }

    @Test func aQuietSessionSaysItsTitleAndAgeOnly() {
        let session = SessionSummary(id: "1", title: "Check the disk", age: "5h")
        #expect(AccessibilityText.session(session, locale: english) == "Check the disk, 5 hours ago")
    }

    @Test func everyStateOfASessionHasAName() {
        for status in ActivityStatus.allCases {
            let session = SessionSummary(id: "1", title: "t", age: "1m", status: status)
            #expect(AccessibilityText.session(session, locale: english).contains(status.label(in: english)))
            #expect(AccessibilityText.session(session, locale: french).contains(status.label(in: french)))
        }
    }

    @Test func aFolderSaysItsCountsAndLocalForARepositoryWithoutRemote() {
        let folder = FolderSummary(
            id: "1", name: "api", branch: "main", isRepo: true, age: "1h", status: .working, sessionCount: 1,
            pullRequestCount: 2)
        #expect(
            AccessibilityText.folder(folder, locale: english)
                == "api, branch main, local, Working, 1 session, 2 open pull requests, 1 hour ago")
        #expect(
            AccessibilityText.folder(folder, locale: french)
                == "api, branche main, local, En cours, 1 session, 2 pull requests ouvertes, il y a 1 heure")
    }

    @Test func aFolderSaysItsRemoteAndNothingOutsideGit() {
        let repository = FolderSummary(id: "1", name: "api", remote: "hubloo/api", age: "1h")
        #expect(AccessibilityText.folder(repository, locale: english) == "api, hubloo/api, 1 hour ago")
        let plain = FolderSummary(id: "2", name: "notes", age: "1h")
        #expect(AccessibilityText.folder(plain, locale: english) == "notes, 1 hour ago")
    }

    @Test func aToolRowSaysItsKindSubjectAndOutcome() {
        let command = ToolRowContent(kind: .command, subject: "npm test", mono: true, result: .failed)
        #expect(AccessibilityText.tool(command, locale: english) == "Command, npm test, Failed")
        #expect(AccessibilityText.tool(command, locale: french) == "Commande, npm test, Échec")
        let search = ToolRowContent(kind: .search, subject: "authenticate", count: "14")
        #expect(AccessibilityText.tool(search, locale: english) == "Search, authenticate, 14")
        let skill = ToolRowContent(kind: .skill, verb: "Skill", subject: "review", result: .running)
        #expect(AccessibilityText.tool(skill, locale: english) == "Skill, Skill review, Working")
    }

    @Test func aFoldLineSaysWhatItHides() {
        let fold = ToolFold(
            label: "5 more actions", isUnfolded: false, subject: "npm test", mono: true, result: .running)
        #expect(AccessibilityText.toolFold(fold, locale: english) == "5 more actions, npm test, Working")
        #expect(AccessibilityText.toolFold(ToolFold(label: "Show less", isUnfolded: true)) == "Show less")
    }

    @Test func everyKindOfToolHasAName() {
        for locale in [english, french] {
            let titles = ToolKind.allCases.map { $0.title(in: locale) }
            #expect(Set(titles).count == titles.count)
            #expect(!titles.contains(""))
        }
    }

    @Test func theContextSaysItsShare() {
        #expect(AccessibilityText.context(fraction: 0.42, locale: english) == "Context used 42%")
        #expect(AccessibilityText.context(fraction: 0.42, locale: french) == "Contexte utilisé 42\u{A0}%")
    }

    @Test func aFileAndAnAgentSayWhatTheirLineShows() {
        #expect(
            AccessibilityText.file(path: "src/a.ts", tag: "new", added: 3, removed: 0, locale: english)
                == "File src/a.ts, new, 3 lines added")
        #expect(
            AccessibilityText.file(path: "src/a.ts", tag: nil, added: 3, removed: 0, locale: french)
                == "Fichier src/a.ts, 3 lignes ajoutées")
        let agent = SubagentSummary(id: "a", name: "Explore", task: "reads the code", status: .done)
        #expect(AccessibilityText.agent(agent, locale: english) == "Explore, Finished, reads the code")
        #expect(AccessibilityText.agent(agent, locale: french) == "Explore, Terminé, reads the code")
    }

    @Test func foldsAndBoxesSayTheirState() {
        #expect(AccessibilityText.expanded(true, locale: english) == "Expanded")
        #expect(AccessibilityText.expanded(false, locale: english) == "Collapsed")
        #expect(AccessibilityText.checkbox(true, locale: english) == "Checked")
        #expect(AccessibilityText.checkbox(false, locale: english) == "Unchecked")
        #expect(AccessibilityText.expanded(true, locale: french) == "Déplié")
        #expect(AccessibilityText.expanded(false, locale: french) == "Replié")
        #expect(AccessibilityText.checkbox(true, locale: french) == "Coché")
        #expect(AccessibilityText.checkbox(false, locale: french) == "Non coché")
    }
}
