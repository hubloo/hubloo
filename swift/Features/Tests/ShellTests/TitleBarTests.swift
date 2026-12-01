import AppKit
import Chat
import Composer
import DesignSystem
import FeatureCore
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
/// it, and check what lies on its title bar.
@MainActor @Suite struct TitleBarLayoutTests {
    @Test func theLineOfTheTrafficLightsHoldsThemAloneOverTheSidebar() async throws {
        let window = try await TitleBarWindow.laidOut()
        let plus = try #require(window.plus)
        #expect(plus.minY >= ShellLayout.titleBarStrip, "+ \(plus)")
        #expect(!window.controls.contains { $0.minX < window.sidebarWidth && $0.minY < ShellLayout.titleBarStrip })
        // The title of the chat, over the card, keeps its own clicks.
        #expect(window.controls.contains { $0.minX > window.sidebarWidth && $0.minY < ShellLayout.titleBarStrip })
    }

    @Test func theNewSessionButtonStandsOnTheLineOfTheNameAsTheButtonOfTheSettings() async throws {
        let window = try await TitleBarWindow.laidOut()
        let plus = try #require(window.plus)
        let name = try #require(window.name)
        let switcher = try #require(window.switcher)
        #expect(abs(plus.midY - name.midY) <= 1, "+ \(plus), name \(name)")
        #expect(abs(plus.maxX - switcher.maxX) < 0.5, "+ \(plus), switcher \(switcher)")
        #expect(plus.size == CGSize(width: Size.profileBlock, height: Size.profileBlock))
    }

    @Test func theNameOfTheAppStandsAsFarFromTheTrafficLightsAsFromTheSwitcher() async throws {
        let window = try await TitleBarWindow.laidOut()
        let name = try #require(window.name)
        let switcher = try #require(window.switcher)
        // Out of the strip a double click fills the screen from, and not a control of it.
        #expect(name.minY >= ShellLayout.titleBarStrip)
        #expect(!window.controls.contains { $0.intersects(name) })
        #expect(abs(name.minX - switcher.minX) < 0.5, "name \(name), switcher \(switcher)")
        // What the eye sees: from the bottom of the traffic lights to the top of the letters, and
        // from the bottom of the letters to the switcher.
        let letters = TitleBarWindow.letters(of: "Hubloo", inLine: name)
        let above = letters.minY - (try window.trafficLights()).maxY
        let below = switcher.minY - letters.maxY
        #expect(abs(above - below) <= 1, "\(above) above the letters, \(below) below them")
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

/// TitleBarWindow hosts the main window on a session in a window styled as the app styles it.
@MainActor private final class TitleBarWindow {
    let window: NSWindow
    private let probe = TitleBarProbe()

    private let host: NSView

    var controls: [CGRect] { probe.controls }
    var name: CGRect? { probe.name }
    var switcher: CGRect? { probe.switcher }
    var plus: CGRect? { probe.plus }
    let sidebarWidth = ColumnLayout.sidebarDefault

    /// laidOut hosts the window and waits, up to a deadline, until it has laid out its title bar and
    /// the top of the sidebar; the tasks of the main actor run while the test waits, as in the app.
    static func laidOut() async throws -> TitleBarWindow {
        let window = try TitleBarWindow()
        let deadline = ContinuousClock.now + .seconds(5)
        while !window.isSettled, ContinuousClock.now < deadline {
            window.layOut()
            try await Task.sleep(for: .milliseconds(10))
        }
        try #require(window.isSettled)
        return window
    }

    /// trafficLights is the box of the traffic lights, from the top leading corner of the window.
    func trafficLights() throws -> CGRect {
        let close = try #require(window.standardWindowButton(.closeButton))
        let zoom = try #require(window.standardWindowButton(.zoomButton))
        let box = close.convert(close.bounds, to: nil).union(zoom.convert(zoom.bounds, to: nil))
        return CGRect(x: box.minX, y: host.bounds.height - box.maxY, width: box.width, height: box.height)
    }

    /// letters is the box the glyphs of text set in the bold title style take in its line, laid at
    /// line: from the baseline, where the font sets it under the top of the line, up and down to the
    /// inked glyphs.
    static func letters(of text: String, inLine line: CGRect) -> CGRect {
        let font = NSFont.boldSystemFont(ofSize: TextStyle.title.size)
        let typeset = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let ink = CTLineGetImageBounds(typeset, nil)
        let baseline = line.minY + font.ascender
        return CGRect(x: line.minX + ink.minX, y: baseline - ink.maxY, width: ink.width, height: ink.height)
    }

    /// isSettled says the title of the chat, the name, the "+" and the switcher are laid.
    private var isSettled: Bool {
        !controls.isEmpty && name != nil && plus != nil && switcher != nil
    }

    private func layOut() {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: .now.addingTimeInterval(0.01))
    }

    private init() throws {
        let size = CGSize(width: 1200, height: 800)
        window = NSWindow(
            contentRect: CGRect(origin: CGPoint(x: -20_000, y: -20_000), size: size),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        let store = PreviewFixtures.store()
        let probe = probe
        let root = HublooWindow(secrets: InMemorySecretStore()) { id in
            ChatScreen(sessionID: id, store: store, outbox: ComposerOutbox())
        } inspector: { _ in
            Color.clear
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
                probe.name = $0[.appName]
                probe.switcher = $0[.viewSwitcher]
                probe.plus = $0[.newSession]
            }
        }
        .previewEnvironment(.light, store: store, navigation: Navigation(selection: .session("s1")))
        let host = NSHostingView(rootView: root)
        window.contentView = host
        self.host = host
    }
}

@MainActor private final class TitleBarProbe {
    var controls: [CGRect] = []
    var name: CGRect?
    var switcher: CGRect?
    var plus: CGRect?
}
