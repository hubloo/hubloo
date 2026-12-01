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
        #expect(abs(window.size.width - toggle.maxX - ShellLayout.inspectorToggleInset) < 0.5, "toggle \(toggle)")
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
        try await window.settle { $0.marks[.inspectorTitle] == nil }

        #expect(window.marks[.inspectorToggle] == shown)
        // The chat takes the room of the inspector: its card runs under the button.
        let title = try #require(window.marks[.chatTitle])
        #expect(title.maxX <= shown.minX - Spacing.s, "chat title \(title), toggle \(shown)")

        window.navigation.toggleInspector()
        try await window.settle { $0.marks[.inspectorTitle] != nil }
        #expect(window.marks[.inspectorToggle] == shown)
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

    @Test func inFullScreenTheToolbarHidesAndTheRowStartsFromTheEdge() async throws {
        let window = try await TitleBarWindow.laidOut()
        let lights = try window.trafficLights()
        let before = window.marks
        let toolbar = try #require(window.window.toolbar)

        // As AppKit posts them, around the move into full screen and out of it.
        NotificationCenter.default.post(name: NSWindow.willEnterFullScreenNotification, object: window.window)
        try await window.settle { abs(($0.marks[.appName]?.minX ?? 0) - Spacing.m) < 0.5 }
        #expect(!toolbar.isVisible, "the band of the toolbar would take the clicks of the row")
        #expect(window.window.toolbar === toolbar)
        for mark in [LayoutMark.newSession, .inspectorToggle, .chatTitle, .inspectorTitle] {
            #expect(window.marks[mark] == before[mark], "\(mark)")
        }

        NotificationCenter.default.post(name: NSWindow.willExitFullScreenNotification, object: window.window)
        try await window.settle { abs(($0.marks[.appName]?.minX ?? 0) - (lights.maxX + Spacing.m)) < 0.5 }
        #expect(toolbar.isVisible)
        #expect(window.titleBarHeight == Size.titleBar)
        #expect(try window.trafficLights() == lights)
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
        #expect(InspectorToggle.menuTitle(isShown: true) == "Hide inspector")
        #expect(InspectorToggle.menuTitle(isShown: false) == "Show inspector")
    }

    @Test func theChatLeavesTheRoomOfTheButtonOverItsCard() {
        // From the trailing edge of the card, the gutter inside the window: the button and a gap.
        let button = ShellLayout.inspectorToggleInset + Size.profileBlock - ShellLayout.gutter
        #expect(ShellLayout.hiddenInspectorHeaderInset == button + Spacing.s)
        #expect(ShellLayout.hiddenInspectorHeaderInset > Spacing.xl)
    }
}

/// TitleBarWindow hosts the main window on a session in a window styled as the app styles it, the
/// inspector of the session shown.
@MainActor private final class TitleBarWindow {
    let window: NSWindow
    let navigation = Navigation(selection: .session("s1"))
    let size = CGSize(width: 1200, height: 800)
    private let probe = TitleBarProbe()
    private let host: NSView

    var controls: [CGRect] { probe.controls }
    var marks: [LayoutMark: CGRect] { probe.marks }

    /// titleBarHeight is the height of the title bar AppKit lays over the content.
    var titleBarHeight: CGFloat { window.frame.height - window.contentLayoutRect.height }

    /// laidOut hosts the window, its session titled title when given, and waits, up to a deadline,
    /// until it has laid out its header row; the tasks of the main actor run while the test waits,
    /// as in the app.
    static func laidOut(title: String? = nil) async throws -> TitleBarWindow {
        let window = try TitleBarWindow(title: title)
        try await window.settle {
            [.appName, .newSession, .viewSwitcher, .inspectorTitle, .inspectorToggle, .chatTitle].allSatisfy(
                $0.marks.keys.contains)
        }
        return window
    }

    /// settle lays the window out until done says so, up to a deadline.
    func settle(until done: (TitleBarWindow) -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !done(self), ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(done(self))
        // The frames of a transition settle a few frames after its last change.
        for _ in 0..<5 {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    /// trafficLights is the box of the traffic lights, from the top leading corner of the window.
    func trafficLights() throws -> CGRect {
        let close = try #require(window.standardWindowButton(.closeButton))
        let zoom = try #require(window.standardWindowButton(.zoomButton))
        let box = close.convert(close.bounds, to: nil).union(zoom.convert(zoom.bounds, to: nil))
        return CGRect(x: box.minX, y: window.frame.height - box.maxY, width: box.width, height: box.height)
    }

    /// letters is the box the glyphs of text set in style take in its line, laid at line: from the
    /// baseline, where the font sets it under the top of the line, up and down to the inked glyphs.
    static func letters(of text: String, inLine line: CGRect, style: TextStyle) -> CGRect {
        // The font the text style draws with, typeset here to find its glyphs.
        // swiftlint:disable:next design_system_fonts
        let font = NSFont.systemFont(ofSize: style.size, weight: style.weight == .bold ? .bold : .semibold)
        let typeset = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let ink = CTLineGetImageBounds(typeset, nil)
        let baseline = line.minY + font.ascender
        return CGRect(x: line.minX + ink.minX, y: baseline - ink.maxY, width: ink.width, height: ink.height)
    }

    private init(title: String?) throws {
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        var sessions = PreviewFixtures.sessions()
        if let title { sessions[0].title = title }
        let store = Store(snapshot: StoreSnapshot(machines: [PreviewFixtures.machineID: .init(sessions: sessions)]))
        let probe = probe
        let root = HublooWindow(secrets: InMemorySecretStore()) { id in
            ChatScreen(sessionID: id, store: store, outbox: ComposerOutbox())
        } inspector: { id in
            InspectorScreen(sessionID: id, store: store)
        }
        .overlayPreferenceValue(TitleBarControls.self) { anchors in
            Color.clear.onGeometryChange(for: [CGRect].self) { proxy in
                let origin = proxy.frame(in: .global).origin
                return anchors.map { proxy[$0].offsetBy(dx: origin.x, dy: origin.y) }
            } action: {
                probe.controls = $0
            }
        }
        .overlayPreferenceValue(LayoutMarks.self) { anchors in
            Color.clear.onGeometryChange(for: [LayoutMark: CGRect].self) { proxy in
                let origin = proxy.frame(in: .global).origin
                return anchors.mapValues { proxy[$0].offsetBy(dx: origin.x, dy: origin.y) }
            } action: {
                probe.marks = $0
            }
        }
        .previewEnvironment(.light, store: store, navigation: navigation)
        let host = NSHostingView(rootView: root)
        window.contentView = host
        self.host = host
    }
}

@MainActor private final class TitleBarProbe {
    var controls: [CGRect] = []
    var marks: [LayoutMark: CGRect] = [:]
}
