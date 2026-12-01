import SwiftUI

/// What the sidebar shows of a session. Every field but the title and the age is optional, and a
/// line with nothing to show is left out rather than written "none".
public struct SessionSummary: Identifiable, Hashable, Sendable {
    /// The identity of the session.
    public let id: String
    /// The name of the project, absent for a session outside any project.
    public var project: String?
    /// The name of the folder the session works in, shown in place of a project it lacks.
    public var folder: String?
    /// The title of the session.
    public var title: String
    /// The branch, absent outside git.
    public var branch: String?
    /// The age of the last activity, already written ("2m").
    public var age: String
    /// The state, absent when there is nothing to say.
    public var status: ActivityStatus?
    /// The pull request of the branch.
    public var pullRequest: PullRequestState?
    /// The lines added and not committed.
    public var added: Int
    /// The lines removed and not committed.
    public var removed: Int

    /// The summary of a session.
    public init(
        id: String, project: String? = nil, folder: String? = nil, title: String, branch: String? = nil,
        age: String, status: ActivityStatus? = nil, pullRequest: PullRequestState? = nil, added: Int = 0,
        removed: Int = 0
    ) {
        self.id = id
        self.project = project
        self.folder = folder
        self.title = title
        self.branch = branch
        self.age = age
        self.status = status
        self.pullRequest = pullRequest
        self.added = added
        self.removed = removed
    }
}

extension SessionSummary {
    /// place is the first line of its block, when shown: its project, or else its folder.
    public func place(showsProject: Bool = true) -> String? {
        showsProject ? project ?? folder : nil
    }

    /// lineCount is the number of lines of its block, which sets its height: the longer of its two
    /// columns, the line of the project or the folder counting only when shown.
    public func lineCount(showsProject: Bool = true) -> Int {
        let leading = (place(showsProject: showsProject) != nil ? 1 : 0) + 1 + (branch != nil ? 1 : 0)
        let trailing = 1 + (status != nil ? 1 : 0) + (pullRequest != nil || added > 0 || removed > 0 ? 1 : 0)
        return max(leading, trailing)
    }
}

/// The block of a session in the sidebar, in two vertically centered columns. On the left the
/// project, or the folder of a session outside any project, the title and the branch; on the right
/// the age, the state, and the pull request with the uncommitted changes. Without either, the title
/// moves up to the first line, beside the age.
public struct SessionBlock: View {
    let session: SessionSummary
    let isSelected: Bool
    let showsProject: Bool
    let showsGroup: Bool
    @Environment(\.theme) private var theme

    /// The block of the given session. Inside a project, whose name is already above, the project
    /// line is hidden. showsGroup marks, beside the age, a session that belongs to a group of chats
    /// where the list shows it apart from its group.
    public init(
        _ session: SessionSummary, isSelected: Bool = false, showsProject: Bool = true, showsGroup: Bool = false
    ) {
        self.session = session
        self.isSelected = isSelected
        self.showsProject = showsProject
        self.showsGroup = showsGroup
    }

    public var body: some View {
        SidebarColumns(alignsTop: place == nil) {
            if let place {
                SidebarMetaLine(symbol: .folder, text: place)
            }
            Text(session.title)
                .textStyle(.heading, tone: .primary, weight: session.status == .unread ? .semibold : .medium)
                .lineLimit(1)
                .frame(height: Size.sidebarLine)
            if let branch = session.branch {
                SidebarMetaLine(symbol: .branch, text: branch)
            }
            HStack(spacing: Spacing.xxs) {
                if showsGroup {
                    Image(.group).iconSize(.small).foregroundStyle(theme.textSecondary)
                }
                Text(session.age).textStyle(.subtitle)
            }
            .frame(height: Size.sidebarLine)
            .sidebarTrailing()
            if let status = session.status {
                StatusIcon(status).frame(height: Size.sidebarLine).sidebarTrailing()
            }
            if session.pullRequest != nil || session.added > 0 || session.removed > 0 {
                HStack(spacing: Spacing.xxs) {
                    if let pullRequest = session.pullRequest {
                        PullRequestIcon(pullRequest)
                    }
                    DiffStats(added: session.added, removed: session.removed)
                }
                .frame(height: Size.sidebarLine)
                .sidebarTrailing()
            }
        }
        .modifier(SidebarSelection(isSelected: isSelected))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.session(session, showsProject: showsProject, showsGroup: showsGroup))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var place: String? {
        session.place(showsProject: showsProject)
    }
}

// The previews show their samples as they are.
// swiftlint:disable design_system_text
private let previewSessions = [
    SessionSummary(
        id: "1", project: "api", title: "Auth in a middleware", branch: "feat/auth-middleware", age: "2m",
        status: .unread,
        added: 48, removed: 24),
    SessionSummary(
        id: "2", project: "api", title: "Users pagination", branch: "feat/users-pagination", age: "14m",
        status: .working, pullRequest: .open, added: 6, removed: 2),
    SessionSummary(
        id: "3", project: "scraper", title: "Retry with backoff", branch: "fix/retry-backoff", age: "3h", status: .done,
        pullRequest: .merged),
    SessionSummary(id: "4", project: "docs", title: "Review the install guide", age: "4h", status: .working),
    SessionSummary(id: "5", folder: "finder-kit", title: "Map the finder kit", age: "5h", status: .done),
    SessionSummary(id: "6", title: "Check disk and RAM", age: "5h", status: .done),
]

private struct SessionBlockPreview: View {
    var body: some View {
        VStack(spacing: Spacing.hairline) {
            ForEach(previewSessions) { session in
                SessionBlock(
                    session, isSelected: session.id == previewSessions.first?.id, showsGroup: session.id == "2")
            }
        }
    }
}

#Preview("Light") { SessionBlockPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { SessionBlockPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
// swiftlint:enable design_system_text
