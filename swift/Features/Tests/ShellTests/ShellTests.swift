import FeatureCore
import Foundation
import Kit
import SwiftUI
import Testing

@testable import Shell

@Suite struct ColumnLayoutTests {
    @Test func givesTheChatTheRest() {
        let widths = ColumnLayout.resolve(total: 1200, sidebar: 260, inspector: 280)
        #expect(widths == ColumnWidths(sidebar: 260, chat: 660, inspector: 280))
    }

    @Test func keepsEveryColumnAtItsMinimum() {
        let widths = ColumnLayout.resolve(total: 1200, sidebar: 100, inspector: 10)
        #expect(widths == ColumnWidths(sidebar: 220, chat: 740, inspector: 240))
    }

    @Test func theInspectorGivesWayFirstThenTheSidebar() {
        #expect(
            ColumnLayout.resolve(total: 1000, sidebar: 300, inspector: 320)
                == ColumnWidths(sidebar: 300, chat: 440, inspector: 260))
        #expect(
            ColumnLayout.resolve(total: 900, sidebar: 300, inspector: 320)
                == ColumnWidths(sidebar: 220, chat: 440, inspector: 240))
    }

    @Test func theHiddenInspectorLeavesItsWidthToTheChat() {
        let widths = ColumnLayout.resolve(total: 900, sidebar: 300, inspector: nil)
        #expect(widths == ColumnWidths(sidebar: 300, chat: 600, inspector: 0))
        #expect(ColumnLayout.resolve(total: 600, sidebar: 300, inspector: nil).sidebar == 220)
    }

    @Test func aDragNeverTakesTheMinimumOfTheChat() {
        #expect(ColumnLayout.sidebarWidth(proposed: 900, total: 1200, inspector: 280) == 480)
        #expect(ColumnLayout.sidebarWidth(proposed: 50, total: 1200, inspector: 280) == 220)
        #expect(ColumnLayout.inspectorWidth(proposed: 900, total: 1200, sidebar: 260) == 500)
        #expect(ColumnLayout.inspectorWidth(proposed: 0, total: 1200, sidebar: 260) == 240)
    }

    @Test func theWindowFitsTheThreeMinimums() {
        #expect(ColumnLayout.minimumWidth == 900)
    }
}

@Suite struct ShellTests {
    @Test func marksTheOpenSessionWhenItHasSomethingUnreadInFront() {
        #expect(ReadTracking.Trigger(sessionID: "s", isUnread: true, isWindowActive: true).needsMarking)
        #expect(!ReadTracking.Trigger(sessionID: "s", isUnread: true, isWindowActive: false).needsMarking)
        #expect(!ReadTracking.Trigger(sessionID: "s", isUnread: false, isWindowActive: true).needsMarking)
        #expect(!ReadTracking.Trigger(sessionID: nil, isUnread: true, isWindowActive: true).needsMarking)
    }

    @Test func marksAgainWhenAnOpenSessionTurnsUnreadOrAppears() {
        let seen = ReadTracking.Trigger(sessionID: "s", isUnread: false, isWindowActive: true)
        let turnedUnread = ReadTracking.Trigger(sessionID: "s", isUnread: true, isWindowActive: true)
        let notYetInStore = ReadTracking.Trigger(sessionID: "s", isUnread: false, isWindowActive: true)
        #expect(seen != turnedUnread)
        #expect(turnedUnread.needsMarking)
        #expect(notYetInStore != turnedUnread)
        let backInFront = ReadTracking.Trigger(sessionID: "s", isUnread: true, isWindowActive: false)
        #expect(backInFront != turnedUnread)
    }

    @Test func followsTheThemeOfTheSettings() {
        #expect(AppearanceScheme.colorScheme(for: .light) == .light)
        #expect(AppearanceScheme.colorScheme(for: .dark) == .dark)
        #expect(AppearanceScheme.colorScheme(for: .auto) == nil)
    }
}
