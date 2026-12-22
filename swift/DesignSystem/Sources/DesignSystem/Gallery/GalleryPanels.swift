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
        GalleryItem("ViewSwitcher, SessionBlock, FolderBlock, ProfileBar", on: .background) {
            VStack(spacing: Spacing.s) {
                ViewSwitcher(selection: $mode)
                VStack(spacing: Spacing.hairline) {
                    SessionBlock(
                        SessionSummary(
                            id: "1", folder: "api", title: "Auth in a middleware", branch: "feat/auth-middleware",
                            age: "2m",
                            status: .unread, added: 48, removed: 24), isSelected: true)
                    SessionBlock(
                        SessionSummary(
                            id: "2", folder: "api", title: "Paginate the users", branch: "feat/users-pagination",
                            age: "14m", status: .working, pullRequest: .open, added: 6, removed: 2))
                    SessionBlock(
                        SessionSummary(
                            id: "3", folder: "finder-kit", title: "Map the finder kit", age: "1h", status: .done))
                    SessionBlock(SessionSummary(id: "4", title: "Check disk and RAM", age: "5h", status: .done))
                    FolderBlock(
                        FolderSummary(
                            id: "api", name: "api", branch: "main", remote: "hubloo/api", age: "2m", status: .unread,
                            sessionCount: 3, pullRequestCount: 2))
                    FolderBlock(FolderSummary(id: "docs", name: "docs", age: "4h", sessionCount: 1))
                }
                ProfileBar(name: "Maxime", avatarColor: .standard) {}
            }
            .frame(width: Size.sidebar)
        }
    }
}

/// The boards of work: the blocks of the sidebar, the cards, the graph, and the texts and files of a
/// page.
struct GalleryBoards: View {
    @State private var tab = 1
    @State private var mode = 0

    var body: some View {
        GalleryItem("TextSwitcher, WorkBlock, SidebarAddRow", on: .background) {
            VStack(spacing: Spacing.s) {
                TextSwitcher([MenuOption(0, title: "Chats"), MenuOption(1, title: "Tasks")], selection: $tab)
                WorkBlock(
                    WorkSummary(
                        id: "1", name: "Home", meta: [MetaLine(.checklist, "1/4")], age: "2m", stage: .running),
                    isSelected: true)
                WorkBlock(
                    WorkSummary(id: "2", name: "Routes", meta: [MetaLine(.folder, "api")], age: "1h", stage: .blocked))
                SidebarAddRow("New space") {}
            }
            .frame(width: Size.sidebar)
        }
        GalleryItem("BoardColumnTitle, BoardCard") {
            HStack(alignment: .top, spacing: Spacing.m) {
                ForEach(Stage.allCases, id: \.self) { stage in
                    VStack(alignment: .leading, spacing: Spacing.s) {
                        BoardColumnTitle(stage, count: 1)
                        BoardCard(title: "Share a ride", lines: [MetaLine(.folder, "api")], age: "2m")
                    }
                }
            }
        }
        GalleryItem("PagePath, EditableText, SymbolSwitcher, FileTile, LinkGraph") {
            VStack(alignment: .leading, spacing: Spacing.m) {
                PagePath([PageStep(id: "1", title: "Home") {}], current: "Share a ride")
                EditableText("Share a ride", placeholder: "New task", role: .title) { _ in }
                EditableText("", placeholder: "Add a description…") { _ in }
                SymbolSwitcher(
                    [
                        SymbolOption(0, symbol: .columns, help: "Board"),
                        SymbolOption(1, symbol: .branch, help: "Graph"),
                    ],
                    selection: $mode)
                HStack(spacing: Spacing.m) {
                    FileTile(
                        "Share API.md", symbol: .fileText, look: .text("# Share API\n\nPOST /shares creates a share."),
                        version: 3)
                    FileTile("figma.com", symbol: .link)
                }
                TextSwitcher(
                    [MenuOption(0, title: "All"), MenuOption(1, title: "Images")], selection: $mode, fillsWidth: false)
                QuietButton("See all") {}
                LinkGraph(
                    nodes: [
                        .init(id: "1", title: "Model", stage: .done, column: 0, row: 0),
                        .init(id: "2", title: "Routes", stage: .running, column: 1, row: 0),
                    ], links: [.init(from: "1", to: "2")]
                ) { _ in }
            }
        }
        GalleryItem("PageTitleRow, ActionMenu, LinkHeading, LinkChip, LinkRow") {
            VStack(alignment: .leading, spacing: Spacing.m) {
                PageTitleRow {
                    EditableText("Share a ride", placeholder: "New task", role: .title) { _ in }
                    ActionMenu("Start the execution") { _ in MenuItem("In a chat") {} }
                }
                LinkHeading("Intention") {}
                LinkChip("Route tests.txt", symbol: .fileText) {}
                LinkRow("Share a ride", symbol: .pullRequest, detail: "api #415") {}
            }
        }
        GalleryItem("PromptSheet") {
            PromptSheet("Add a link", placeholder: "https://…", action: "Add") { _ in }
        }
        GalleryItem("CheckSheet") { CheckSheet.sample }
    }
}
