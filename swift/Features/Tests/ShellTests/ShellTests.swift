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
