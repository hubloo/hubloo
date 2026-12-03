import SwiftUI

/// What the sidebar shows of a folder.
public struct FolderSummary: Identifiable, Hashable, Sendable {
    /// The identity of the folder.
    public let id: String
    /// The name of the folder.
    public var name: String
    /// The active branch.
    public var branch: String?
    /// The remote of its repository as `owner/repo`.
    public var remote: String?
    /// Whether it lies in a git repository: one without remote shows "local".
    public var isRepo: Bool
    /// The age of the last activity, already written ("2m").
    public var age: String
    /// The most important state among its sessions.
    public var status: ActivityStatus?
    /// The number of sessions in progress.
    public var sessionCount: Int
    /// The number of open pull requests.
    public var pullRequestCount: Int

    /// The summary of a folder; one with a remote lies in a repository.
    public init(
        id: String, name: String, branch: String? = nil, remote: String? = nil, isRepo: Bool = false, age: String,
        status: ActivityStatus? = nil, sessionCount: Int = 0, pullRequestCount: Int = 0
    ) {
        self.id = id
        self.name = name
        self.branch = branch
        self.remote = remote
        self.isRepo = isRepo || remote != nil
        self.age = age
        self.status = status
        self.sessionCount = sessionCount
        self.pullRequestCount = pullRequestCount
    }
}

extension FolderSummary {
    /// repository is the line of its repository: its remote, "local" for a repository without one,
    /// nil outside git.
    public func repository(in locale: Locale = .current) -> String? {
        remote ?? (isRepo ? LocalizedStringResource("local", bundle: #bundle).string(in: locale) : nil)
    }

    /// lineCount is the number of lines of its block, which sets its height: the longer of its two
    /// columns.
    public var lineCount: Int {
        let leading = 1 + (branch != nil ? 1 : 0) + (isRepo ? 1 : 0)
        let trailing = 1 + (status != nil ? 1 : 0) + (sessionCount > 0 || pullRequestCount > 0 ? 1 : 0)
        return max(leading, trailing)
    }
}

/// The block of a folder in the sidebar: the name in bold, the branch and the remote on the left;
/// the age, the state and the neutral counts of sessions and pull requests on the right.
public struct FolderBlock: View {
    let folder: FolderSummary
    let isSelected: Bool
    @Environment(\.locale) private var locale

    /// The block of the given folder.
    public init(_ folder: FolderSummary, isSelected: Bool = false) {
        self.folder = folder
        self.isSelected = isSelected
    }

    public var body: some View {
        SidebarColumns {
            Text(folder.name)
                .textStyle(.heading)
                .lineLimit(1)
                .frame(height: Size.sidebarLine)
            if let branch = folder.branch {
                SidebarMetaLine(symbol: .branch, text: branch)
            }
            // The one exception to "nothing when empty": a repository without remote says so.
            if let repository = folder.repository(in: locale) {
                SidebarMetaLine(symbol: .book, text: repository)
            }
            Text(folder.age)
                .textStyle(.subtitle)
                .frame(height: Size.sidebarLine)
                .sidebarTrailing()
            if let status = folder.status {
                StatusIcon(status).frame(height: Size.sidebarLine).sidebarTrailing()
            }
            if folder.sessionCount > 0 || folder.pullRequestCount > 0 {
                counts.sidebarTrailing()
            }
        }
        .modifier(SidebarSelection(isSelected: isSelected))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(AccessibilityText.folder(folder, locale: locale))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var counts: some View {
        HStack(spacing: Spacing.s) {
            if folder.sessionCount > 0 {
                SidebarMetaLine(symbol: .sessions, text: "\(folder.sessionCount)")
            }
            if folder.pullRequestCount > 0 {
                SidebarMetaLine(symbol: .pullRequest, text: "\(folder.pullRequestCount)")
            }
        }
        .fixedSize()
    }
}

private let previewFolders = [
    FolderSummary(
        id: "1", name: "api", branch: "main", remote: "hubloo/api", age: "2m", status: .unread, sessionCount: 3,
        pullRequestCount: 2),
    FolderSummary(
        id: "2", name: "landing", branch: "main", remote: "hubloo/landing", age: "1h", status: .working, sessionCount: 2
    ),
    FolderSummary(id: "3", name: "scripts", branch: "main", isRepo: true, age: "3h", sessionCount: 1),
    FolderSummary(id: "4", name: "notes", age: "2d"),
]

private struct FolderBlockPreview: View {
    var body: some View {
        VStack(spacing: Spacing.hairline) {
            ForEach(previewFolders) { folder in
                FolderBlock(folder, isSelected: folder.id == previewFolders.first?.id)
            }
        }
    }
}

#Preview("Light") { FolderBlockPreview().previewSurface(.light, on: .background, width: Size.sidebar) }

#Preview("Dark") { FolderBlockPreview().previewSurface(.dark, on: .background, width: Size.sidebar) }
