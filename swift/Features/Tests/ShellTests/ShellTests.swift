import DesignSystem
import FeatureCore
import Foundation
import Kit
import SwiftUI
import Synchronization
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

    @Test func theChosenWidthsFollowTheZoomAboveTheMinimums() {
        let large = Zoom(percent: 150)
        #expect(
            ColumnLayout.resolve(total: 1400, sidebar: 260, inspector: 280, zoom: large)
                == ColumnWidths(sidebar: 390, chat: 590, inspector: 420))
        #expect(
            ColumnLayout.resolve(total: 1180, sidebar: 260, inspector: 280, zoom: large)
                == ColumnWidths(sidebar: 390, chat: 440, inspector: 350), "the inspector still gives way first")
        #expect(
            ColumnLayout.resolve(total: 1200, sidebar: 240, inspector: 250, zoom: Zoom(percent: 85))
                == ColumnWidths(sidebar: 220, chat: 740, inspector: 240), "the minimums keep their size")
        #expect(ColumnLayout.minimumWidth == 900, "a zoom never widens the window")
    }

    @Test func aDragKeepsTheWidthAtTheActualSize() {
        let large = Zoom(percent: 150)
        #expect(ColumnLayout.sidebarWidth(proposed: 390, total: 1400, inspector: 420, zoom: large) == 260)
        #expect(ColumnLayout.inspectorWidth(proposed: 420, total: 1400, sidebar: 390, zoom: large) == 280)
        let kept = ColumnLayout.sidebarWidth(proposed: 300, total: 1400, inspector: 420, zoom: large)
        #expect(ColumnLayout.resolve(total: 1400, sidebar: kept, inspector: 280, zoom: large).sidebar == 300)
    }

    @Test func chatsKeepTheirMinimumAtEveryZoom() {
        let large = Zoom(percent: 150)
        #expect(
            ColumnLayout.resolve(total: 1400, sidebar: 260, inspector: 280, chats: 2, zoom: large)
                == ColumnWidths(sidebar: 280, chat: 880, inspector: 240), "the inspector, then the sidebar, give way")
        #expect(
            ColumnLayout.resolve(total: 1300, sidebar: 260, inspector: 280, chats: 2, zoom: large)
                == ColumnWidths(sidebar: 390, chat: 910, inspector: 0), "the inspector hides for two chats")
        #expect(
            ColumnLayout.resolve(total: 1100, sidebar: 260, inspector: nil, chats: 2, zoom: large)
                == ColumnWidths(sidebar: 220, chat: 880, inspector: 0), "the sidebar gives way to their minimum")
        #expect(ColumnLayout.sidebarWidth(proposed: 900, total: 1300, inspector: 0, chats: 2, zoom: large) == 280)
    }

    @Test func chatsSideBySideKeepTheirMinimumWithoutTheInspector() {
        #expect(ColumnLayout.minimumWidth(chats: 1) == 900)
        #expect(ColumnLayout.minimumWidth(chats: 2) == 1100)
        #expect(ColumnLayout.minimumWidth(chats: 3) == 1540)
        #expect(ColumnLayout.fitsInspector(total: 900, chats: 1))
        #expect(!ColumnLayout.fitsInspector(total: 1339, chats: 2))
        #expect(ColumnLayout.fitsInspector(total: 1340, chats: 2))
        #expect(ColumnLayout.minimumWidthWithInspector(chats: 2) == 1340)
        #expect(ColumnLayout.chatsThatFit(width: 1512) == 2, "a laptop holds two")
        #expect(ColumnLayout.chatsThatFit(width: 1540) == 3)
        #expect(ColumnLayout.chatsThatFit(width: 800) == 1, "one chat always shows")
    }

    @Test func theInspectorHidesForChatsTheWindowCannotHoldBesideIt() {
        #expect(
            ColumnLayout.resolve(total: 1200, sidebar: 260, inspector: 280, chats: 2)
                == ColumnWidths(sidebar: 260, chat: 940, inspector: 0))
        #expect(
            ColumnLayout.resolve(total: 1500, sidebar: 260, inspector: 280, chats: 2)
                == ColumnWidths(sidebar: 260, chat: 960, inspector: 280))
        #expect(
            ColumnLayout.resolve(total: 1360, sidebar: 260, inspector: 280, chats: 2)
                == ColumnWidths(sidebar: 240, chat: 880, inspector: 240), "the inspector, then the sidebar, give way")
        #expect(ColumnLayout.sidebarWidth(proposed: 900, total: 1200, inspector: 0, chats: 2) == 320)
        #expect(ColumnLayout.inspectorWidth(proposed: 900, total: 1500, sidebar: 260, chats: 2) == 360)
    }

    @Test func theSmallChatOfATaskIsWiderThanTheInspector() {
        let chat = SideColumn.taskChat("dev")
        #expect(ColumnLayout.taskChatDefault == 460)
        #expect(
            ColumnLayout.resolve(total: 1400, sidebar: 260, inspector: ColumnLayout.taskChatDefault, side: chat)
                == ColumnWidths(sidebar: 260, chat: 680, inspector: 460))
        #expect(
            ColumnLayout.resolve(total: 1400, sidebar: 260, inspector: 100, side: chat)
                == ColumnWidths(sidebar: 260, chat: 820, inspector: 320), "never narrower than its minimum")
        #expect(
            ColumnLayout.resolve(total: 1400, sidebar: 260, inspector: 460, side: chat, zoom: Zoom(percent: 120))
                == ColumnWidths(sidebar: 312, chat: 536, inspector: 552), "it follows the zoom")
        #expect(ColumnLayout.inspectorWidth(proposed: 0, total: 1400, sidebar: 260, side: chat) == 320)
        #expect(ColumnLayout.inspectorWidth(proposed: 900, total: 1400, sidebar: 260, side: chat) == 700)
        let kept = ColumnLayout.inspectorWidth(
            proposed: 600, total: 1600, sidebar: 260, side: chat, zoom: Zoom(percent: 120))
        #expect(kept == 500, "kept at the actual size")
    }

    @Test func theSmallChatGivesWayToThePageOfTheTask() {
        let chat = SideColumn.taskChat("dev")
        #expect(
            ColumnLayout.resolve(total: 1100, sidebar: 260, inspector: 460, side: chat)
                == ColumnWidths(sidebar: 260, chat: 440, inspector: 400), "the small chat first")
        #expect(
            ColumnLayout.resolve(total: 1000, sidebar: 260, inspector: 460, side: chat)
                == ColumnWidths(sidebar: 240, chat: 440, inspector: 320), "then the sidebar")
        #expect(ColumnLayout.minimumWidthWithInspector(chats: 1, side: chat) == 980)
        #expect(ColumnLayout.fitsInspector(total: 980, chats: 1, side: chat))
        #expect(!ColumnLayout.fitsInspector(total: 979, chats: 1, side: chat))
        #expect(
            ColumnLayout.resolve(total: 979, sidebar: 260, inspector: 460, side: chat)
                == ColumnWidths(sidebar: 260, chat: 719, inspector: 0), "it hides where there is no room for it")
    }

    @Test func chatsShareTheCentreEqually() {
        let bounds = CGRect(x: 10, y: 0, width: 1000, height: 500)
        #expect(
            EqualColumns.frames(in: bounds, count: 2, spacing: Spacing.s) == [
                CGRect(x: 10, y: 0, width: 496, height: 500), CGRect(x: 514, y: 0, width: 496, height: 500),
            ])
        #expect(EqualColumns.frames(in: bounds, count: 1, spacing: Spacing.s) == [bounds])
        #expect(EqualColumns.frames(in: bounds, count: 0, spacing: Spacing.s).isEmpty)
    }

    @Test func theWindowWidensWithinItsScreen() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 900)
        let frame = CGRect(x: 100, y: 50, width: 1000, height: 800)
        #expect(
            WindowRoom.widened(frame, toContent: 1100, chrome: 0, within: screen)
                == CGRect(x: 100, y: 50, width: 1100, height: 800), "to the right while the screen goes on")
        #expect(
            WindowRoom.widened(frame.offsetBy(dx: 500, dy: 0), toContent: 1100, chrome: 0, within: screen)
                == CGRect(x: 412, y: 50, width: 1100, height: 800), "to the left where the screen ends")
        #expect(
            WindowRoom.widened(frame, toContent: 1540, chrome: 0, within: screen)
                == CGRect(x: 0, y: 50, width: 1512, height: 800), "as far as the screen allows")
        #expect(WindowRoom.widened(frame, toContent: 900, chrome: 0, within: screen) == frame)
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
        #expect(AppearanceScheme.readingSize(for: .small) == .small)
        #expect(AppearanceScheme.readingSize(for: .medium) == .medium)
        #expect(AppearanceScheme.readingSize(for: .large) == .large)
    }
}

@Suite struct ViewTrackingTests {
    @Test func tellsTheServiceOnlyOfASessionItCanReach() {
        #expect(ViewTracking.Trigger(sessionID: "s", isReachable: true).viewedSessionID == "s")
        #expect(ViewTracking.Trigger(sessionID: "s", isReachable: false).viewedSessionID == nil)
        #expect(ViewTracking.Trigger(sessionID: nil, isReachable: true).viewedSessionID == nil)
    }

    @Test func tellsAgainWhenTheMachineConnectsAgain() {
        let offline = ViewTracking.Trigger(sessionID: "s", isReachable: false)
        let back = ViewTracking.Trigger(sessionID: "s", isReachable: true)
        #expect(offline != back)
    }

    @Test func saysTheSessionIsShownThenThatItLeft() async {
        let calls = Mutex<[Bool]>([])
        await ViewTracking.show(until: {}, view: { viewed in calls.withLock { $0.append(viewed) } })
        #expect(calls.withLock { $0 } == [true, false])
    }

    @Test func saysTheSessionLeftOnceTheTaskIsCancelled() async {
        let calls = Mutex<[Bool]>([])
        let task = Task {
            await ViewTracking.show(view: { viewed in
                try Task.checkCancellation()
                calls.withLock { $0.append(viewed) }
            })
        }
        while calls.withLock({ $0.isEmpty }) { await Task.yield() }
        task.cancel()
        await task.value
        #expect(calls.withLock { $0 } == [true, false])
    }

    @Test func goesOnWhenTheServiceRefuses() async {
        struct Refused: Error {}
        let calls = Mutex(0)
        await ViewTracking.show(
            until: {},
            view: { _ in
                calls.withLock { $0 += 1 }
                throw Refused()
            })
        #expect(calls.withLock { $0 } == 2)
    }
}

@Suite struct MarkReadRetryTests {
    private struct Refused: Error {}

    @Test func triesAgainWithABackoffUntilTheServiceAccepts() async {
        let attempts = Mutex(0)
        let waits = Mutex<[Duration]>([])

        await ReadTracking.markRead(
            sleep: { delay in waits.withLock { $0.append(delay) } },
            mark: {
                let attempt = attempts.withLock { count in
                    count += 1
                    return count
                }
                if attempt < 3 { throw Refused() }
            })

        #expect(attempts.withLock { $0 } == 3)
        #expect(waits.withLock { $0 } == [.milliseconds(500), .seconds(1)])
    }

    @Test func givesUpAfterTheLastDelay() async {
        let attempts = Mutex(0)
        await ReadTracking.markRead(
            delays: [.zero, .zero], sleep: { _ in },
            mark: {
                attempts.withLock { $0 += 1 }
                throw Refused()
            })
        #expect(attempts.withLock { $0 } == 3)
    }

    @MainActor @Test func waitsOnTheSystemClock() async {
        let attempts = Mutex(0)

        await ReadTracking.markRead(
            delays: [.milliseconds(10)],
            mark: {
                let attempt = attempts.withLock { count in
                    count += 1
                    return count
                }
                if attempt < 2 { throw Refused() }
            })

        #expect(attempts.withLock { $0 } == 2)
    }

    @Test func stopsOnceCancelled() async {
        let attempts = Mutex(0)
        let task = Task {
            await ReadTracking.markRead(
                sleep: SystemClock.sleep,
                mark: {
                    attempts.withLock { $0 += 1 }
                    throw Refused()
                })
        }
        task.cancel()
        await task.value
        #expect(attempts.withLock { $0 } <= 1)
    }
}
