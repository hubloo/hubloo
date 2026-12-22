import Foundation

/// AccessibilityText writes, in words, what VoiceOver says of the components whose states are icons
/// or signs: a block of the sidebar, a tool row, a diff, the context of a session. The views read the
/// sentence as their label rather than letting VoiceOver spell their symbols. Each function takes
/// the locale of the sentence, the current one by default.
public enum AccessibilityText {
    /// diff says the lines added and removed, nil without change: "48 lines added, 1 line removed".
    public static func diff(added: Int, removed: Int, locale: Locale = .current) -> String? {
        let parts = [
            added > 0
                ? LocalizedStringResource("\(added) lines added", bundle: #bundle).string(in: locale) : nil,
            removed > 0
                ? LocalizedStringResource("\(removed) lines removed", bundle: #bundle).string(in: locale) : nil,
        ]
        return sentence(parts).nilIfEmpty
    }

    /// images says how many images a message carries: "2 images".
    public static func images(_ count: Int, locale: Locale = .current) -> String {
        LocalizedStringResource("\(count) images", bundle: #bundle).string(in: locale)
    }

    /// age says a compact age of `Format.age`, in English or in French, in words: "2m" is "2 minutes
    /// ago". A text it does not read is said as it is.
    public static func age(_ compact: String, locale: Locale = .current) -> String {
        let units: [(suffix: String, unit: Calendar.Component)] = [
            (" sem.", .weekOfYear), ("w", .weekOfYear), ("m", .minute), ("h", .hour), ("j", .day), ("d", .day),
        ]
        for unit in units where compact.hasSuffix(unit.suffix) {
            guard let value = Int(compact.dropLast(unit.suffix.count)) else { continue }
            return ago(value, unit.unit).string(in: locale)
        }
        return compact
    }

    /// pullRequest names a pull request by its state: "open pull request".
    public static func pullRequest(_ state: PullRequestState, locale: Locale = .current) -> String {
        let resource: LocalizedStringResource =
            switch state {
            case .draft: LocalizedStringResource("draft pull request", bundle: #bundle)
            case .open: LocalizedStringResource("open pull request", bundle: #bundle)
            case .merged: LocalizedStringResource("merged pull request", bundle: #bundle)
            case .closed: LocalizedStringResource("closed pull request", bundle: #bundle)
            }
        return resource.string(in: locale)
    }

    /// session says a block of the sidebar: the title, that it is in a group when that shows, the task
    /// or the folder when shown, the branch, the state, the pull request, the uncommitted changes and
    /// the age.
    public static func session(
        _ session: SessionSummary, showsFolder: Bool = true, showsGroup: Bool = false, locale: Locale = .current
    ) -> String {
        sentence([
            session.title,
            showsGroup ? LocalizedStringResource("in a group", bundle: #bundle).string(in: locale) : nil,
            place(of: session, showsFolder: showsFolder, locale: locale),
            session.branch.map { LocalizedStringResource("branch \($0)", bundle: #bundle).string(in: locale) },
            session.status?.label(in: locale),
            session.pullRequest.map { pullRequest($0, locale: locale) },
            diff(added: session.added, removed: session.removed, locale: locale),
            age(session.age, locale: locale),
        ])
    }

    /// place says the first line of a block of the sidebar, when shown.
    private static func place(of session: SessionSummary, showsFolder: Bool, locale: Locale) -> String? {
        if let task = session.task {
            return LocalizedStringResource("task \(task)", bundle: #bundle).string(in: locale)
        }
        guard showsFolder, let folder = session.folder else { return nil }
        return LocalizedStringResource("folder \(folder)", bundle: #bundle).string(in: locale)
    }

    /// folder says a block of a folder: its name, branch, repository, state, counts and age.
    public static func folder(_ folder: FolderSummary, locale: Locale = .current) -> String {
        let sessions = folder.sessionCount
        let pullRequests = folder.pullRequestCount
        return sentence([
            folder.name,
            folder.branch.map { LocalizedStringResource("branch \($0)", bundle: #bundle).string(in: locale) },
            folder.repository(in: locale),
            folder.status?.label(in: locale),
            sessions > 0 ? LocalizedStringResource("\(sessions) sessions", bundle: #bundle).string(in: locale) : nil,
            pullRequests > 0
                ? LocalizedStringResource("\(pullRequests) open pull requests", bundle: #bundle).string(in: locale)
                : nil,
            age(folder.age, locale: locale),
        ])
    }

    /// tool says a small action of the agent: its kind, its verb and subject, its count and its
    /// outcome: "Command, npm test, Failed".
    public static func tool(_ content: ToolRowContent, locale: Locale = .current) -> String {
        let subject = [content.verb, content.subject].compactMap { $0 }.joined(separator: " ")
        return sentence([
            content.kind.title(in: locale), subject, content.count, content.result.map { result($0, locale: locale) },
        ])
    }

    /// toolFold says the line that folds a long block of tools: what it hides, the action folded
    /// away it names and its outcome: "5 more actions, npm test, Working".
    public static func toolFold(_ fold: ToolFold, locale: Locale = .current) -> String {
        sentence([fold.label, fold.subject, fold.result.map { result($0, locale: locale) }])
    }

    /// result names the outcome of a small action.
    public static func result(_ result: ToolResult, locale: Locale = .current) -> String {
        switch result {
        case .running: ActivityStatus.working.label(in: locale)
        case .failed: ActivityStatus.failed.label(in: locale)
        }
    }

    /// context says the first line of the inspector: "Context used 42%".
    public static func context(fraction: Double, locale: Locale = .current) -> String {
        let share = Format.percent(fraction, locale: locale)
        return LocalizedStringResource("Context used \(share)", bundle: #bundle).string(in: locale)
    }

    /// file says the header of a file card: its path, its tag and its diff.
    public static func file(path: String, tag: String?, added: Int, removed: Int, locale: Locale = .current)
        -> String
    {
        sentence([
            LocalizedStringResource("File \(path)", bundle: #bundle).string(in: locale), tag,
            diff(added: added, removed: removed, locale: locale),
        ])
    }

    /// agent says a line of a sub-agent: its name, its state and its task.
    public static func agent(_ agent: SubagentSummary, locale: Locale = .current) -> String {
        sentence([agent.name, agent.status.label(in: locale), agent.task])
    }

    /// expanded says whether a content that folds is shown.
    public static func expanded(_ isExpanded: Bool, locale: Locale = .current) -> String {
        isExpanded
            ? LocalizedStringResource("Expanded", bundle: #bundle).string(in: locale)
            : LocalizedStringResource("Collapsed", bundle: #bundle).string(in: locale)
    }

    /// checkbox says whether an item of a task list is checked.
    public static func checkbox(_ isChecked: Bool, locale: Locale = .current) -> String {
        isChecked
            ? LocalizedStringResource("Checked", bundle: #bundle).string(in: locale)
            : LocalizedStringResource("Unchecked", bundle: #bundle).string(in: locale)
    }

    /// sentence joins the parts given, the empty ones left out, as VoiceOver pauses between them.
    static func sentence(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }

    /// ago says how long ago, in one unit: "2 minutes ago".
    private static func ago(_ value: Int, _ unit: Calendar.Component) -> LocalizedStringResource {
        switch unit {
        case .minute: LocalizedStringResource("\(value) minutes ago", bundle: #bundle)
        case .hour: LocalizedStringResource("\(value) hours ago", bundle: #bundle)
        case .day: LocalizedStringResource("\(value) days ago", bundle: #bundle)
        default: LocalizedStringResource("\(value) weeks ago", bundle: #bundle)
        }
    }
}

extension ToolKind {
    /// title names the kind for VoiceOver, which the icon alone shows on screen.
    public var title: String {
        title(in: .current)
    }

    /// title names the kind in the language of locale.
    public func title(in locale: Locale) -> String {
        let resource: LocalizedStringResource =
            switch self {
            case .read: LocalizedStringResource("Read", bundle: #bundle)
            case .image: LocalizedStringResource("Image", bundle: #bundle)
            case .search: LocalizedStringResource("Search", bundle: #bundle)
            case .files: LocalizedStringResource("Files", bundle: #bundle)
            case .command: LocalizedStringResource("Command", bundle: #bundle)
            case .webSearch: LocalizedStringResource("Web search", bundle: #bundle)
            case .webFetch: LocalizedStringResource("Web page", bundle: #bundle)
            case .mcp: LocalizedStringResource("MCP", bundle: #bundle)
            case .skill: LocalizedStringResource("Skill", bundle: #bundle)
            case .other: LocalizedStringResource("Tool", bundle: #bundle)
            }
        return resource.string(in: locale)
    }
}

extension String {
    fileprivate var nilIfEmpty: String? { isEmpty ? nil : self }
}
