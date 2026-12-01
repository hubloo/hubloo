import SwiftUI

/// What the sidebar shows of a project.
public struct ProjectSummary: Identifiable, Hashable, Sendable {
    /// The identity of the project.
    public let id: String
    /// The name of the project.
    public var name: String
    /// The active branch.
    public var branch: String?
    /// The remote as `owner/repo`; a project without remote shows "local".
    public var remote: String?
    /// The age of the last activity, already written ("2m").
    public var age: String
    /// The most important state among its sessions.
    public var status: ActivityStatus?
    /// The number of sessions in progress.
    public var sessionCount: Int
    /// The number of open pull requests.
    public var pullRequestCount: Int

    /// The summary of a project.
    public init(
        id: String, name: String, branch: String? = nil, remote: String? = nil, age: String,
        status: ActivityStatus? = nil,
        sessionCount: Int = 0, pullRequestCount: Int = 0
    ) {
        self.id = id
        self.name = name
        self.branch = branch
        self.remote = remote
        self.age = age
        self.status = status
        self.sessionCount = sessionCount
        self.pullRequestCount = pullRequestCount
    }
}

extension ProjectSummary {
    /// lineCount is the number of lines of its block, which sets its height: the longer of its two
    /// columns.
    public var lineCount: Int {
        let leading = 1 + (branch != nil ? 1 : 0) + 1
        let trailing = 1 + (status != nil ? 1 : 0) + (sessionCount > 0 || pullRequestCount > 0 ? 1 : 0)
        return max(leading, trailing)
    }
}

/// The block of a project in the sidebar: the name in bold, the branch and the remote on the left;
/// the age, the state and the neutral counts of sessions and pull requests on the right.
public struct ProjectBlock: View {
    let project: ProjectSummary
    let isSelected: Bool

    /// The block of the given project.
    public init(_ project: ProjectSummary, isSelected: Bool = false) {
        self.project = project
        self.isSelected = isSelected
    }

    public var body: some View {
        SidebarColumns {
            Text(project.name)
                .textStyle(.heading)
                .lineLimit(1)
                .frame(height: Size.sidebarLine)
            if let branch = project.branch {
                SidebarMetaLine(symbol: .branch, text: branch)
            }
            // The one exception to "nothing when empty": a project without remote says so.
            SidebarMetaLine(symbol: .book, text: project.remote ?? String(localized: "local", bundle: #bundle))
            Text(project.age)
                .textStyle(.subtitle)
                .frame(height: Size.sidebarLine)
                .sidebarTrailing()
            if let status = project.status {
                StatusIcon(status).frame(height: Size.sidebarLine).sidebarTrailing()
            }
            if project.sessionCount > 0 || project.pullRequestCount > 0 {
                counts.sidebarTrailing()
            }
        }
        .modifier(SidebarSelection(isSelected: isSelected))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.project(project))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var counts: some View {
        HStack(spacing: Spacing.s) {
            if project.sessionCount > 0 {
                SidebarMetaLine(symbol: .sessions, text: "\(project.sessionCount)")
            }
            if project.pullRequestCount > 0 {
                SidebarMetaLine(symbol: .pullRequest, text: "\(project.pullRequestCount)")
            }
        }
        .fixedSize()
    }
}

private let previewProjects = [
    ProjectSummary(
        id: "1", name: "api", branch: "main", remote: "hubloo/api", age: "2m", status: .unread, sessionCount: 3,
        pullRequestCount: 2),
    ProjectSummary(
        id: "2", name: "landing", branch: "main", remote: "hubloo/landing", age: "1h", status: .working, sessionCount: 2
    ),
    ProjectSummary(id: "3", name: "docs", age: "4h", sessionCount: 1),
]

private struct ProjectBlockPreview: View {
    var body: some View {
        VStack(spacing: Spacing.hairline) {
            ForEach(previewProjects) { project in
                ProjectBlock(project, isSelected: project.id == previewProjects.first?.id)
            }
        }
    }
}

#Preview("Light") { ProjectBlockPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { ProjectBlockPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
