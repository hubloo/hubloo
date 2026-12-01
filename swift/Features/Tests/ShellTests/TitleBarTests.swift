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

    @Test func readsThePreferencesOfTheUser() throws {
        let defaults = try #require(UserDefaults(suiteName: "TitleBarActionTests"))
        defaults.removePersistentDomain(forName: "TitleBarActionTests")
        defaults.set("Minimize", forKey: "AppleActionOnDoubleClick")
        #expect(TitleBarAction.current(defaults) == .minimize)
        defaults.removePersistentDomain(forName: "TitleBarActionTests")
    }
}

@Suite struct TrafficLightsTests {
    @Test func aTitleStartsPastTheZoomButton() {
        #expect(TrafficLights.inset(zoomButtonMaxX: 69, isFullScreen: false) == 69 + Spacing.s)
    }

    @Test func aWindowThatSaysNothingTakesTheWidthOfTheDesignSystem() {
        #expect(TrafficLights.inset(zoomButtonMaxX: nil, isFullScreen: false) == Size.trafficLights)
    }

    @Test func aWindowInFullScreenLeavesNoRoomForThem() {
        #expect(TrafficLights.inset(zoomButtonMaxX: 69, isFullScreen: true) == 0)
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
    @Test func theNewSessionButtonAndTheTitleOfTheChatAreControlsOfTheTitleBar() throws {
        let window = try TitleBarWindow()
        let plus = try #require(window.controls.first { $0.maxY <= ShellLayout.titleBarStrip + 1 })
        #expect(plus.maxX <= window.sidebarWidth)
        #expect(window.controls.contains { $0.minX > window.sidebarWidth && $0.minY < ShellLayout.titleBarStrip })
    }

    @Test func theNameOfTheAppLiesPastTheTrafficLightsBeforeTheNewSessionButton() throws {
        let window = try TitleBarWindow()
        let name = try #require(window.name)
        let plus = try #require(window.controls.min { $0.minX < $1.minX })
        let zoom = try #require(window.window.standardWindowButton(.zoomButton))
        let zoomMaxX = zoom.convert(zoom.bounds, to: nil).maxX
        #expect(abs(name.minX - (zoomMaxX + Spacing.s)) <= 1, "name \(name), zoom button ends at \(zoomMaxX)")
        #expect(name.maxX <= plus.minX)
        #expect(abs(name.midY - plus.midY) <= 1)
        #expect(name.maxY <= ShellLayout.titleBarStrip)
    }

    @Test func aClickOnTheStripIsLeftToTheWindowButATrafficLightKeepsItsOwn() throws {
        let window = try TitleBarWindow()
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

    var controls: [CGRect] { probe.controls }
    var name: CGRect? { probe.name }
    let sidebarWidth = ColumnLayout.sidebarDefault

    init() throws {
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
            Color.clear.onGeometryChange(for: CGRect?.self) { proxy in
                let origin = proxy.frame(in: .global).origin
                return anchors[.appName].map { proxy[$0].offsetBy(dx: origin.x, dy: origin.y) }
            } action: {
                probe.name = $0
            }
        }
        .previewEnvironment(.light, store: store, navigation: Navigation(selection: .session("s1")))
        let host = NSHostingView(rootView: root)
        window.contentView = host
        for _ in 0..<50 where probe.controls.count < 2 || probe.name == nil || probe.name?.minX == Size.trafficLights {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: .now.addingTimeInterval(0.01))
        }
        try #require(probe.controls.count >= 2)
    }
}

@MainActor private final class TitleBarProbe {
    var controls: [CGRect] = []
    var name: CGRect?
}
