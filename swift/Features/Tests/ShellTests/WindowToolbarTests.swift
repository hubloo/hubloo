import AppKit
import Chat
import Composer
import DesignSystem
import FeatureCore
import Inspector
import Kit
import SwiftUI
import Testing

@testable import Shell

/// WindowToolbarTests check the toolbar the main window keeps, off screen in a window never ordered
/// front: it comes back when something takes it away, and hides in full screen, as the style of the
/// window says.
@MainActor @Suite struct WindowToolbarTests {
    @Test func inFullScreenTheToolbarHidesAndTheRowStartsFromTheEdge() async throws {
        let window = try await TitleBarWindow.laidOut()
        let lights = try window.trafficLights()
        let before = window.marks
        let toolbar = try #require(window.window.toolbar)

        // As AppKit moves the window into full screen and out of it: its style, then a notification.
        window.window.isInFullScreen = true
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window.window)
        try await window.settle { abs(($0.marks[.appName]?.minX ?? 0) - Spacing.sm) < 0.5 }
        #expect(!toolbar.isVisible, "the band of the toolbar would take the clicks of the row")
        #expect(window.window.toolbar === toolbar)
        for mark in [LayoutMark.newSession, .inspectorToggle, .chatTitle, .inspectorTitle] {
            #expect(window.marks[mark] == before[mark], "\(mark)")
        }

        window.window.isInFullScreen = false
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window.window)
        try await window.settle { abs(($0.marks[.appName]?.minX ?? 0) - (lights.maxX + Spacing.m)) < 0.5 }
        #expect(toolbar.isVisible)
        #expect(window.titleBarHeight == Size.titleBar)
        #expect(try window.trafficLights() == lights)
    }
    @Test func aMoveIntoFullScreenThatNeverHappensLeavesTheRowAsItWas() async throws {
        let window = try await TitleBarWindow.laidOut()
        let before = window.marks
        let toolbar = try #require(window.window.toolbar)

        // The window says it will fill the screen, then never does.
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window.window)
        try await window.settle { _ in true }

        #expect(toolbar.isVisible)
        #expect(window.titleBarHeight == Size.titleBar)
        #expect(window.marks[.appName] == before[.appName])
    }
    @Test func aMoveIntoFullScreenThatFailsComesBackWithTheNextResize() async throws {
        let window = try await TitleBarWindow.laidOut()
        let name = try #require(window.marks[.appName])
        let toolbar = try #require(window.window.toolbar)
        window.window.isInFullScreen = true
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window.window)
        try await window.settle { abs(($0.marks[.appName]?.minX ?? 0) - Spacing.sm) < 0.5 }

        // The move fails: no notification says the window left full screen, its frame comes back.
        window.window.isInFullScreen = false
        NotificationCenter.default.post(name: NSWindow.didResizeNotification, object: window.window)
        try await window.settle { $0.marks[.appName] == name }
        #expect(toolbar.isVisible)
        #expect(window.titleBarHeight == Size.titleBar)
    }
    @Test func theToolbarComesBackWhenItIsRemovedReplacedHiddenOrRestyled() async throws {
        let window = try await TitleBarWindow.laidOut()

        window.window.toolbar = nil
        #expect(window.window.toolbar?.identifier == ToolbarInstaller.identifier)
        #expect(window.titleBarHeight == Size.titleBar)

        window.window.toolbar = NSToolbar(identifier: "another")
        #expect(window.window.toolbar?.identifier == ToolbarInstaller.identifier)

        window.window.toolbarStyle = .expanded
        #expect(window.window.toolbarStyle == .unified)

        window.window.toolbar?.isVisible = false
        #expect(window.window.toolbar?.isVisible == true)
        #expect(window.titleBarHeight == Size.titleBar)
        let lights = try window.trafficLights()
        #expect(abs(lights.midY - Size.titleBar / 2) <= 0.5, "traffic lights \(lights)")
    }
}
