import SwiftUI

/// An element of the lists of the gallery.
struct GalleryEntry: Identifiable {
    let id: Int
    let title: String
}

/// The blocks of the inspector.
struct GalleryInspector: View {
    private let commits = (1...12).map { GalleryEntry(id: $0, title: "Commit \($0)") }

    var body: some View {
        GalleryItem("ContextStrip, LimitsSection, InspectorSection, Row, CollapsibleList, Tile", on: .background) {
            HStack(alignment: .top, spacing: Spacing.l) {
                VStack(spacing: Spacing.s) {
                    ContextStrip(fraction: 0.42)
                    LimitsSection(
                        [
                            UsageLimit(name: "Week", fraction: 0.38), UsageLimit(name: "Fable", fraction: 0.71),
                            UsageLimit(name: "Sonnet", fraction: 0.12),
                        ], reset: "resets Mon 9 AM")
                    InspectorSection("Agents") {
                        Row("Security", value: "1 min 12") { StatusIcon(.working, size: .medium) }
                        Row("Doc", value: "22 s") { StatusIcon(.done, size: .medium) }
                    }
                }
                .frame(width: Size.inspector)
                VStack(spacing: Spacing.s) {
                    InspectorSection("Git") {
                        Row("feat/auth-middleware", symbol: .branch, value: "↑3", mono: true)
                        Row("auth", mono: true) {
                            RowIcon(.worktree)
                        } trailing: {
                            DiffStats(added: 48, removed: 24)
                        }
                        Row("Auth in a middleware", value: "#142") { PullRequestIcon(.open, size: .medium) }
                    } accessory: {
                        ExternalLinkButton {}
                    }
                    InspectorSection("Commits") {
                        CollapsibleList(commits, limit: 3, label: .count) {
                            Row($0.title, symbol: .commit, value: "2m")
                        }
                    }
                    InspectorSection(nil) {
                        HStack(spacing: Spacing.xs) {
                            Tile("Context", value: "42", unit: "%", fraction: 0.42)
                            Tile("Duration", value: "12", unit: "min")
                        }
                    }
                }
                .frame(width: Size.inspector)
            }
        }
    }
}

/// The sidebar.
struct GallerySidebar: View {
    @State private var mode = SidebarMode.inProgress

    var body: some View {
        GalleryItem("ViewSwitcher, SessionBlock, ProjectBlock, ProfileBar", on: .background) {
            VStack(spacing: Spacing.s) {
                ViewSwitcher(selection: $mode)
                VStack(spacing: Spacing.hairline) {
                    SessionBlock(
                        SessionSummary(
                            id: "1", project: "api", title: "Auth in a middleware", branch: "feat/auth-middleware",
                            age: "2m",
                            status: .unread, added: 48, removed: 24), isSelected: true)
                    SessionBlock(
                        SessionSummary(
                            id: "2", project: "api", title: "Paginate the users", branch: "feat/users-pagination",
                            age: "14m", status: .working, pullRequest: .open, added: 6, removed: 2))
                    SessionBlock(
                        SessionSummary(
                            id: "3", folder: "finder-kit", title: "Map the finder kit", age: "1h", status: .done))
                    SessionBlock(SessionSummary(id: "4", title: "Check disk and RAM", age: "5h", status: .done))
                    ProjectBlock(
                        ProjectSummary(
                            id: "api", name: "api", branch: "main", remote: "hubloo/api", age: "2m", status: .unread,
                            sessionCount: 3, pullRequestCount: 2))
                    ProjectBlock(ProjectSummary(id: "docs", name: "docs", age: "4h", sessionCount: 1))
                }
                ProfileBar(name: "Maxime", avatar: .standard) {}
            }
            .frame(width: Size.sidebar)
        }
    }
}
