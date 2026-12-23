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

@Suite struct TitleBarActionTests {
    @Test func followsTheChoiceOfTheMac() {
        #expect(TitleBarAction.from(action: "Maximize", miniaturizes: nil) == .zoom)
        #expect(TitleBarAction.from(action: "Fill", miniaturizes: nil) == .zoom)
        #expect(TitleBarAction.from(action: "Minimize", miniaturizes: nil) == .minimize)
        #expect(TitleBarAction.from(action: "None", miniaturizes: nil) == .none)
    }

    @Test func aMacThatSaysNothingZoomsUnlessItsOlderSettingMinimizes() {
        #expect(TitleBarAction.from(action: nil, miniaturizes: nil) == .zoom)
        #expect(TitleBarAction.from(action: nil, miniaturizes: false) == .zoom)
        #expect(TitleBarAction.from(action: nil, miniaturizes: true) == .minimize)
        #expect(TitleBarAction.from(action: "Minimize", miniaturizes: false) == .minimize)
    }

    @Test func aChoiceThisVersionDoesNotKnowZooms() {
        #expect(TitleBarAction.from(action: "Something", miniaturizes: true) == .zoom)
    }

    @Test func readsThePreferencesOfTheUser() {
        let chosen: [String: Any] = ["AppleActionOnDoubleClick": "Minimize"]
        #expect(TitleBarAction.current { chosen[$0] } == .minimize)
        let older: [String: Any] = ["AppleMiniaturizeOnDoubleClick": true]
        #expect(TitleBarAction.current { older[$0] } == .minimize)
        #expect(TitleBarAction.current { _ in nil } == .zoom)
    }
}

@Suite struct WindowFillTests {
    private let screen = CGRect(x: 0, y: 40, width: 1500, height: 900)
    private let fallback = CGSize(width: 1180, height: 760)

    @Test func aWindowFillsTheScreenAndKeepsItsFrameToGoBackTo() {
        let frame = CGRect(x: 100, y: 120, width: 1000, height: 700)
        let filled = WindowFill.toggle(
            frame: frame, screen: screen, restore: nil, screens: [screen], fallback: fallback)
        #expect(filled == WindowFill.Toggle(frame: screen, restore: frame))
        let back = WindowFill.toggle(
            frame: screen, screen: screen, restore: frame, screens: [screen], fallback: fallback)
        #expect(back == WindowFill.Toggle(frame: frame, restore: nil))
    }

    @Test func aWindowAPointOffTheScreenFillsIt() {
        let nearly = screen.insetBy(dx: 0.5, dy: 0.5)
        #expect(
            WindowFill.toggle(frame: nearly, screen: screen, restore: nil, screens: [screen], fallback: fallback)
                .restore == nil)
    }

    @Test func aWindowThatFillsTheScreenWithNothingToGoBackToTakesTheFallbackCentred() {
        let back = WindowFill.toggle(frame: screen, screen: screen, restore: nil, screens: [screen], fallback: fallback)
        #expect(back.frame == CGRect(x: 160, y: 110, width: 1180, height: 760))
        #expect(back.restore == nil)
    }

    @Test func aFrameOnAScreenSinceUnpluggedIsDropped() {
        let gone = CGRect(x: 3000, y: 0, width: 1000, height: 700)
        let back = WindowFill.toggle(
            frame: screen, screen: screen, restore: gone, screens: [screen], fallback: fallback)
        #expect(back.frame == CGRect(x: 160, y: 110, width: 1180, height: 760))
    }

    @Test func aFallbackLargerThanTheScreenKeepsWithinIt() {
        let small = CGRect(x: 0, y: 0, width: 800, height: 600)
        let back = WindowFill.toggle(frame: small, screen: small, restore: nil, screens: [screen], fallback: fallback)
        #expect(back.frame == small)
    }
}

@Suite struct TitleBarClickTests {
    private let plus = CGRect(x: 200, y: 12, width: 28, height: 28)

    @Test func aClickInTheStripOutOfTheControlsIsOnTheTitleBar() {
        #expect(TitleBarClick.isOnTitleBar(CGPoint(x: 120, y: 20), stripHeight: 40, controls: [plus]))
        #expect(TitleBarClick.isOnTitleBar(CGPoint(x: 600, y: 2), stripHeight: 40, controls: [plus]))
    }

    @Test func aClickOnAControlIsTheControls() {
        #expect(!TitleBarClick.isOnTitleBar(CGPoint(x: 210, y: 20), stripHeight: 40, controls: [plus]))
    }

    @Test func aClickBelowTheStripIsTheContents() {
        #expect(!TitleBarClick.isOnTitleBar(CGPoint(x: 120, y: 40), stripHeight: 40, controls: [plus]))
        #expect(!TitleBarClick.isOnTitleBar(CGPoint(x: 120, y: 300), stripHeight: 40, controls: []))
    }
}

/// TitleBarLayoutTests lay the main window out off screen, never ordered front, as the app shows
/// it, and check its header row: the traffic lights centred in it, the name of the app and the "+"
/// beside them, "Session" and the button of the inspector at the other end, on the same line.
@MainActor @Suite struct TitleBarLayoutTests {
    @Test func theHeaderRowIsAnEmptyUnifiedToolbarThatCentresTheTrafficLights() async throws {
        let window = try await TitleBarWindow.laidOut()
        let toolbar = try #require(window.window.toolbar)
        #expect(toolbar.identifier == ToolbarInstaller.identifier)
        #expect(toolbar.items.isEmpty)
        #expect(window.window.toolbarStyle == .unified)
        #expect(window.titleBarHeight == Size.titleBar)
        let lights = try window.trafficLights()
        #expect(abs(lights.midY - Size.titleBar / 2) <= 0.5, "traffic lights \(lights)")
    }

    @Test func theNameAndThePlusStandOnTheLineOfTheTrafficLights() async throws {
        let window = try await TitleBarWindow.laidOut()
        let lights = try window.trafficLights()
        let name = try #require(window.marks[.appName])
        let plus = try #require(window.marks[.newSession])
        let switcher = try #require(window.marks[.viewSwitcher])
        #expect(abs(name.minX - (lights.maxX + Spacing.m)) <= 0.5, "name \(name), traffic lights \(lights)")
        let letters = TitleBarWindow.letters(of: "Hubloo", inLine: name, style: .title)
        #expect(abs(letters.midY - lights.midY) <= 1, "letters \(letters), traffic lights \(lights)")
        #expect(abs(plus.midY - lights.midY) <= 0.5, "+ \(plus), traffic lights \(lights)")
        #expect(abs(plus.maxX - switcher.maxX) < 0.5, "+ \(plus), switcher \(switcher)")
        #expect(plus.size == CGSize(width: Size.profileBlock, height: Size.profileBlock))
    }

    @Test func theSwitcherStandsRightUnderTheHeaderRow() async throws {
        let window = try await TitleBarWindow.laidOut()
        let plus = try #require(window.marks[.newSession])
        let switcher = try #require(window.marks[.viewSwitcher])
        #expect(switcher.minY >= ShellLayout.titleBarStrip, "switcher \(switcher)")
        #expect(abs(switcher.minY - plus.maxY - Spacing.m) <= 0.5, "+ \(plus), switcher \(switcher)")
    }

    @Test func theSidebarHasOneEdgeOnEachSide() async throws {
        let window = try await TitleBarWindow.laidOut()
        func table(in view: NSView) -> NSTableView? {
            (view as? NSTableView) ?? view.subviews.lazy.compactMap(table).first
        }
        let list = try #require(window.window.contentView.flatMap(table))
        let rows = list.convert(list.bounds, to: nil)
        let plus = try #require(window.marks[.newSession])
        let switcher = try #require(window.marks[.viewSwitcher])
        #expect(abs(switcher.minX - Spacing.sm) < 0.5, "switcher \(switcher)")
        #expect(abs(rows.minX - switcher.minX) < 0.5, "rows \(rows), switcher \(switcher)")
        #expect(abs(rows.maxX - switcher.maxX) < 0.5, "rows \(rows), switcher \(switcher)")
        #expect(abs(rows.maxX - plus.maxX) < 0.5, "rows \(rows), + \(plus)")
    }

    @Test func sessionAndTheButtonOfTheInspectorMirrorTheNameAndThePlus() async throws {
        let window = try await TitleBarWindow.laidOut()
        let lights = try window.trafficLights()
        let title = try #require(window.marks[.inspectorTitle])
        let toggle = try #require(window.marks[.inspectorToggle])
        let name = try #require(window.marks[.appName])
        #expect(title.height < name.height, "a step under the name: Session \(title), name \(name)")
        let letters = TitleBarWindow.letters(of: "Session", inLine: title, style: .sectionTitle)
        #expect(abs(letters.midY - lights.midY) <= 1, "letters \(letters), traffic lights \(lights)")
        #expect(abs(toggle.midY - lights.midY) <= 0.5, "toggle \(toggle), traffic lights \(lights)")
        #expect(toggle.size == CGSize(width: Size.profileBlock, height: Size.profileBlock))
        #expect(abs(window.size.width - toggle.maxX - Spacing.m) < 0.5, "over its blocks: toggle \(toggle)")
        let inspector = window.size.width - ColumnLayout.inspectorDefault
        #expect(abs(title.minX - inspector - Spacing.m) < 0.5, "Session \(title)")
    }

    @Test func theTitleOfTheChatStandsOnTheLineOfTheTrafficLights() async throws {
        let window = try await TitleBarWindow.laidOut()
        let lights = try window.trafficLights()
        let title = try #require(window.marks[.chatTitle])
        let letters = TitleBarWindow.letters(of: "Auth as middleware", inLine: title, style: .sectionTitle)
        #expect(abs(letters.midY - lights.midY) <= 1, "letters \(letters), traffic lights \(lights)")
        #expect(title.height < TextStyle.title.size, "chat title \(title)")
    }

    @Test func theButtonOfTheInspectorStaysWhereItIsOnceTheInspectorIsHidden() async throws {
        let window = try await TitleBarWindow.laidOut()
        let shown = try #require(window.marks[.inspectorToggle])

        window.navigation.toggleInspector()
        try await window.settle { $0.marks[.inspectorToggle]?.width == Size.iconButton }

        // Under the pointer that hid the inspector, in the corner of the card.
        let hidden = try #require(window.marks[.inspectorToggle])
        #expect(shown.contains(hidden), "hidden \(hidden), shown \(shown)")
        #expect(hidden.midY == shown.midY)
        // The chat takes the room of the inspector: its card runs under the button.
        let title = try #require(window.marks[.chatTitle])
        #expect(title.maxX <= shown.minX - Spacing.s, "chat title \(title), toggle \(shown)")

        window.navigation.toggleInspector()
        try await window.settle { $0.marks[.inspectorToggle] == shown }
    }

    @Test func theTitleOfALongChatStopsBeforeTheButtonOfTheHiddenInspector() async throws {
        let window = try await TitleBarWindow.laidOut(title: String(repeating: "A very long title ", count: 20))
        window.navigation.toggleInspector()
        try await window.settle { $0.marks[.inspectorTitle] == nil }
        let title = try #require(window.marks[.chatTitle])
        let toggle = try #require(window.marks[.inspectorToggle])
        #expect(title.maxX <= toggle.minX - Spacing.s, "chat title \(title), toggle \(toggle)")
    }

    @Test func theTrafficLightsStayCentredAsTheWindowResizes() async throws {
        let window = try await TitleBarWindow.laidOut()
        window.window.setFrame(
            CGRect(origin: window.window.frame.origin, size: CGSize(width: 960, height: 600)), display: false)
        try await window.settle { abs(($0.marks[.inspectorToggle]?.maxX ?? 0) - (960 - Spacing.m)) < 0.5 }
        let lights = try window.trafficLights()
        #expect(abs(lights.midY - Size.titleBar / 2) <= 0.5, "traffic lights \(lights)")
        #expect(window.titleBarHeight == Size.titleBar)
        let toggle = try #require(window.marks[.inspectorToggle])
        #expect(abs(toggle.midY - lights.midY) <= 0.5)
    }

    @Test func theButtonsOfTheRowKeepTheirClicksAndItsTitlesLeaveThemToTheWindow() async throws {
        let window = try await TitleBarWindow.laidOut()
        let plus = try #require(window.marks[.newSession])
        let toggle = try #require(window.marks[.inspectorToggle])
        let name = try #require(window.marks[.appName])
        let title = try #require(window.marks[.inspectorTitle])
        #expect(window.controls.contains(plus))
        #expect(window.controls.contains(toggle))
        #expect(!window.controls.contains { $0.intersects(name) })
        #expect(!window.controls.contains { $0.intersects(title) })
        // The title of the chat, over the card, keeps its own clicks.
        #expect(window.controls.contains(try #require(window.marks[.chatTitle])))
    }

    @Test func aClickOnTheStripIsLeftToTheWindowButATrafficLightKeepsItsOwn() async throws {
        let window = try await TitleBarWindow.laidOut()
        let height = window.window.frame.height
        // In window coordinates, from the bottom: the strip over the empty sidebar and over the card.
        #expect(!TitleBarWatcher.isTaken(at: CGPoint(x: 120, y: height - 6), in: window.window))
        #expect(!TitleBarWatcher.isTaken(at: CGPoint(x: 600, y: height - 4), in: window.window))
        let close = try #require(window.window.standardWindowButton(.closeButton))
        let center = close.convert(CGPoint(x: close.bounds.midX, y: close.bounds.midY), to: nil)
        #expect(TitleBarWatcher.isTaken(at: center, in: window.window))
    }
}

@Suite struct InspectorToggleTests {
    @Test func saysWhatAClickDoesWithItsShortcut() {
        #expect(InspectorToggle.help(isShown: true) == "Hide inspector (⌥⌘I)")
        #expect(InspectorToggle.help(isShown: false) == "Show inspector (⌥⌘I)")
        #expect(
            InspectorToggle.help(isShown: false, isEnabled: false) == "No room for the inspector beside these chats",
            "a button the screen leaves no room says why it does nothing")
        #expect(InspectorToggle.menuTitle(isShown: true) == "Hide Inspector")
        #expect(InspectorToggle.menuTitle(isShown: false) == "Show Inspector")
    }

    @Test func theChatLeavesTheRoomOfTheButtonOverItsCard() {
        // From the trailing edge of the card, the gutter inside the window: the button and a gap.
        let corner = ShellLayout.inspectorToggleInset(isOnCard: true) - ShellLayout.gutter
        #expect(ShellLayout.hiddenInspectorHeaderInset == corner + Size.iconButton + Spacing.s)
        #expect(ShellLayout.hiddenInspectorHeaderInset > Spacing.xl)
    }
}
