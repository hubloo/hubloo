import Foundation

/// AccessibilityText writes, in French words, what VoiceOver says of the components whose states are
/// icons or signs: a block of the sidebar, a tool row, a diff, the context of a session. The views
/// read the sentence as their label rather than letting VoiceOver spell their symbols.
public enum AccessibilityText {
    /// diff says the lines added and removed, nil without change: "48 lignes ajoutées, 1 ligne
    /// supprimée".
    public static func diff(added: Int, removed: Int) -> String? {
        let parts = [
            added > 0 ? "\(Format.count(added)) \(plural(added, "ligne ajoutée", "lignes ajoutées"))" : nil,
            removed > 0 ? "\(Format.count(removed)) \(plural(removed, "ligne supprimée", "lignes supprimées"))" : nil,
        ]
        return sentence(parts).nilIfEmpty
    }

    /// age says a compact age of `Format.age` in words: "2m" is "il y a 2 minutes".
    public static func age(_ compact: String) -> String {
        let units: [(suffix: String, words: (one: String, many: String))] = [
            (" sem.", ("semaine", "semaines")), ("m", ("minute", "minutes")), ("h", ("heure", "heures")),
            ("j", ("jour", "jours")),
        ]
        for unit in units where compact.hasSuffix(unit.suffix) {
            if let value = Int(compact.dropLast(unit.suffix.count)) {
                return "il y a \(value) \(plural(value, unit.words.one, unit.words.many))"
            }
        }
        return compact
    }

    /// pullRequest names a pull request by its state: "pull request ouverte".
    public static func pullRequest(_ state: PullRequestState) -> String {
        "pull request \(state.label.lowercased())"
    }

    /// session says a block of the sidebar: the title, the project when shown, the branch, the
    /// state, the pull request, the uncommitted changes and the age.
    public static func session(_ session: SessionSummary, showsProject: Bool = true) -> String {
        sentence([
            session.title,
            showsProject ? session.project.map { "projet \($0)" } : nil,
            session.branch.map { "branche \($0)" },
            session.status?.label,
            session.pullRequest.map(pullRequest),
            diff(added: session.added, removed: session.removed),
            age(session.age),
        ])
    }

    /// project says a block of a project: its name, branch, remote, state, counts and age.
    public static func project(_ project: ProjectSummary) -> String {
        let sessions = project.sessionCount
        let pullRequests = project.pullRequestCount
        return sentence([
            project.name,
            project.branch.map { "branche \($0)" },
            project.remote ?? "local",
            project.status?.label,
            sessions > 0 ? "\(Format.count(sessions)) \(plural(sessions, "session", "sessions"))" : nil,
            pullRequests > 0
                ? "\(Format.count(pullRequests)) \(plural(pullRequests, "pull request ouverte", "pull requests ouvertes"))"
                : nil,
            age(project.age),
        ])
    }

    /// tool says a small action of the agent: its kind, its verb and subject, its count and its
    /// outcome: "Commande, npm test, Échec".
    public static func tool(_ content: ToolRowContent) -> String {
        let subject = [content.verb, content.subject].compactMap { $0 }.joined(separator: " ")
        return sentence([content.kind.title, subject, content.count, content.result.map(result)])
    }

    /// result names the outcome of a small action.
    public static func result(_ result: ToolResult) -> String {
        switch result {
        case .running: ActivityStatus.working.label
        case .succeeded: ActivityStatus.done.label
        case .failed: ActivityStatus.failed.label
        }
    }

    /// context says the first line of the inspector: "Contexte utilisé 42 %, durée 12 min".
    public static func context(fraction: Double, duration: TimeInterval?) -> String {
        sentence(["Contexte utilisé \(Format.percent(fraction))", duration.map { "durée \(Format.minutes($0))" }])
    }

    /// file says the header of a file card: its path, its tag and its diff.
    public static func file(path: String, tag: String?, added: Int, removed: Int) -> String {
        sentence(["Fichier \(path)", tag, diff(added: added, removed: removed)])
    }

    /// agent says a line of a sub-agent: its name, its state and its task.
    public static func agent(_ agent: SubagentSummary) -> String {
        sentence([agent.name, agent.status.label, agent.task])
    }

    /// expanded says whether a content that folds is shown.
    public static func expanded(_ isExpanded: Bool) -> String {
        isExpanded ? "Déplié" : "Replié"
    }

    /// checkbox says whether an item of a task list is checked.
    public static func checkbox(_ isChecked: Bool) -> String {
        isChecked ? "Coché" : "Non coché"
    }

    /// sentence joins the parts given, the empty ones left out, as VoiceOver pauses between them.
    static func sentence(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private static func plural(_ count: Int, _ one: String, _ many: String) -> String {
        count > 1 ? many : one
    }
}

extension ToolKind {
    /// title names the kind for VoiceOver, which the icon alone shows on screen.
    public var title: String {
        switch self {
        case .read: "Lecture"
        case .image: "Image"
        case .search: "Recherche"
        case .files: "Fichiers"
        case .command: "Commande"
        case .webSearch: "Recherche web"
        case .webFetch: "Page web"
        case .mcp: "MCP"
        case .skill: "Skill"
        case .other: "Outil"
        }
    }
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
