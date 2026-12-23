import SwiftUI
import Testing

@testable import DesignSystem

/// The dock that lists the things it asks about: all of them, however many, its answers in view.
@MainActor @Suite struct PermissionDockTests {
    private let actions = [
        DockAction(id: "allow", title: "Allow", isPrimary: true, key: .return) {},
        DockAction(id: "refuse", title: "Deny", key: .escape) {},
    ]

    /// height is how tall the dock over groups stands in the narrowest small chat of a task, which has
    /// room for it.
    private func height(_ groups: [DockGroup], room: CGFloat = 2_000) -> CGFloat {
        let dock = PermissionDock("Add folders to the task?", groups: groups, actions: actions)
        let width = Size.taskChatMinimum - 2 * Spacing.m
        return NSHostingController(rootView: dock).sizeThatFits(in: CGSize(width: width, height: room)).height
    }

    private func folders(_ count: Int, under holder: String = "~/dev") -> DockGroup {
        DockGroup(holder, items: (0..<count).map { "repository-\($0)" })
    }

    @Test(arguments: Zoom.levels)
    func aLongListScrollsRatherThanPushTheAnswersAway(zoom: Zoom) {
        Zoom.with(zoom) {
            let bare = height([])
            let few = height([folders(3)])
            let many = height([folders(60)])
            #expect(few > bare + 3 * TextStyle.text.size, "a line for each")
            #expect(few < many)
            #expect(many <= (bare + Spacing.s + Size.dockList).rounded(.up))
            #expect(many == height([folders(600)]), "no taller, however long")
        }
    }

    @Test(arguments: Zoom.levels)
    func theListGivesWayToTheAnswersInAShortWindow(zoom: Zoom) {
        Zoom.with(zoom) {
            let bare = height([])
            let room = bare + Spacing.s + Size.dockList / 2
            let many = height([folders(60)], room: room)
            #expect(many <= room.rounded(.up))
            #expect(many > bare + Spacing.s, "some of the list shows")
            #expect(height([folders(1)], room: room) == height([folders(1)]), "a short one stays as it is")
        }
    }

    @Test func eightFoldersShowWithoutAScroll() {
        // Two groups in the narrowest small chat of a task, as the clones of a machine stand.
        let bare = height([])
        let eight = height([folders(6, under: "~/Documents/development"), folders(2, under: "~/Documents/archive")])
        #expect(eight < bare + Spacing.s + Size.dockList)
    }

    @Test func aPathTooLongForTheDockGoesOnUnderItself() {
        let short = height([DockGroup("~/dev", items: ["api"])])
        let long = height([DockGroup("~/" + String(repeating: "development/", count: 12), items: ["api"])])
        #expect(long > short + TextStyle.subtitle.size, "whole, never cut")
    }
}
