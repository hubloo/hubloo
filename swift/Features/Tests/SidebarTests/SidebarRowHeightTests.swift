#if os(macOS)
    import AppKit
    import DesignSystem
    import FeatureCore
    import FeatureTesting
    import Foundation
    import QuartzCore
    import SwiftUI
    import Testing

    @testable import Kit
    @testable import Sidebar

    /// ShownSidebar is the En cours view of three sessions of one folder, in a window ordered in off
    /// every screen: AppKit animates the new height of a row only in a window that shows.
    @MainActor
    private final class ShownSidebar {
        let store: Store
        let model = SidebarModel()
        let window = OffscreenWindow(size: CGSize(width: Size.sidebar, height: 600))

        init() {
            let now = Date()
            let sessions = (1...3).map {
                PreviewFixtures.session(
                    "height\($0)", "Session \($0)", cwd: "/dev/api", state: .done, minutesAgo: Double($0), now: now)
            }
            store = Store(snapshot: StoreSnapshot(machines: [PreviewFixtures.machineID: .init(sessions: sessions)]))
            let settings = PreviewFixtures.settingsModel()
            try? settings.update {
                $0.folders = FolderList(folders: [
                    Folder(id: "/dev/api", name: "api", paths: [PreviewFixtures.machineID: "/dev/api"], created: now)
                ])
            }
            let navigation = Navigation(selection: .session("height1"))
            model.attach(store: store, settings: settings, navigation: navigation)
            window.contentView = NSHostingView(
                rootView: SidebarPage(mode: .inProgress)
                    .frame(width: Size.sidebar, height: 600)
                    .environment(model).environment(store).environment(settings).environment(navigation))
            window.orderFrontRegardless()
        }

        /// table is the table of the list.
        var table: NSTableView? {
            Self.views(in: window.contentView).lazy.compactMap { $0 as? NSTableView }.first
        }

        /// draw lays out and draws the window, as a frame of the display does.
        func draw() {
            window.contentView?.layoutSubtreeIfNeeded()
            window.contentView?.displayIfNeeded()
            CATransaction.flush()
        }

        /// giveBranch tells the store the branch of the session sessionID.
        func giveBranch(to sessionID: String) {
            var git = Hubloo_V1_GitState()
            git.sessionID = sessionID
            git.isRepo = true
            git.cwd = "/dev/api"
            git.root = "/dev/api"
            git.branch = "main"
            store.apply(git)
        }

        func close() {
            model.detach()
            window.orderOut(nil)
            window.contentView = nil
        }

        private static func views(in root: NSView?) -> [NSView] {
            guard let root else { return [] }
            return [root] + root.subviews.flatMap { views(in: $0) }
        }
    }

    @MainActor @Suite struct SidebarRowHeightTests {
        /// A session whose branch comes in grows by a line: its block takes the new height of its row
        /// with the row, or the block stands off its row and the next row cuts it.
        @Test func aSessionThatGainsItsBranchFillsItsTallerRow() async {
            let sidebar = ShownSidebar()
            defer { sidebar.close() }
            await eventually("the rows are laid out") {
                sidebar.draw()
                guard let table = sidebar.table, table.numberOfRows == 3 else { return false }
                return table.view(atColumn: 0, row: 0, makeIfNecessary: false) != nil
            }
            guard let table = sidebar.table else { return }
            let before = table.rect(ofRow: 0).height

            sidebar.giveBranch(to: "height1")
            await eventually("the row grows") {
                sidebar.draw()
                return table.rect(ofRow: 0).height > before
            }
            // The row grows over an animation of a third of a second: at every pass meanwhile, and
            // after it, the block fills the row. A busy machine passes fewer times, never wrongly.
            var heights: Set<CGFloat> = []
            for _ in 0..<40 {
                sidebar.draw()
                try? await Task.sleep(for: .milliseconds(15))
                guard let cell = table.view(atColumn: 0, row: 0, makeIfNecessary: false) else { continue }
                heights.insert(cell.frame.height)
            }
            #expect(heights == [table.rect(ofRow: 0).height])
        }
    }
#endif
