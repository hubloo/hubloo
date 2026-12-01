import DesignSystem
import Foundation
import Testing

@testable import FeatureCore

/// The zoom of the tests is handed to a recorder, never to the design system, whose tokens the tests
/// running beside them read.
@MainActor @Suite struct InterfaceZoomTests {
    private final class Applied {
        var zooms: [Int] = []
    }

    /// run runs the command of shortcut, which must be enabled.
    private func run(_ shortcut: AppShortcut, on zoom: InterfaceZoom) throws {
        let command = try #require(zoom.command(for: shortcut))
        command()
    }

    private func makeDefaults() throws -> (UserDefaults, String) {
        let suite = "hubloo.tests.zoom.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }

    @Test func startsAtTheActualSizeAndHandsItToTheDesignSystem() {
        let applied = Applied()
        let zoom = InterfaceZoom { applied.zooms.append($0.percent) }
        #expect(zoom.zoom == .actualSize)
        #expect(applied.zooms == [100])
    }

    @Test func zoomsInAndOutAStepAtATimeWithinTheLevels() throws {
        let applied = Applied()
        let zoom = InterfaceZoom { applied.zooms.append($0.percent) }
        for _ in 0..<4 { try run(.zoomIn, on: zoom) }
        #expect(zoom.zoom.percent == 150)
        #expect(zoom.command(for: .zoomIn) == nil, "the largest zoom disables ⌘+")
        for _ in 0..<7 { zoom.command(for: .zoomOut)?() }
        #expect(zoom.zoom.percent == 85)
        #expect(zoom.command(for: .zoomOut) == nil, "the smallest zoom disables ⌘-")
        #expect(applied.zooms == [100, 110, 120, 135, 150, 135, 120, 110, 100, 90, 85])
    }

    @Test func commandZeroPutsTheActualSizeBack() throws {
        let applied = Applied()
        let zoom = InterfaceZoom { applied.zooms.append($0.percent) }
        #expect(zoom.command(for: .actualSize) == nil, "nothing to put back at the actual size")
        try run(.zoomOut, on: zoom)
        try run(.actualSize, on: zoom)
        #expect(zoom.zoom == .actualSize)
        #expect(applied.zooms == [100, 90, 100])
    }

    @Test func aCommandStepsFromTheZoomWhenItRuns() throws {
        let zoom = InterfaceZoom { _ in }
        let zoomIn = try #require(zoom.command(for: .zoomIn))
        zoomIn()
        zoomIn()
        #expect(zoom.zoom.percent == 120, "two presses before the menu updates take two steps")
    }

    @Test func answersTheShortcutsOfTheZoomOnly() {
        let zoom = InterfaceZoom { _ in }
        for shortcut in AppShortcut.allCases where !shortcut.isZoom {
            #expect(zoom.command(for: shortcut) == nil, "\(shortcut)")
        }
    }

    @Test func keepsTheZoomBetweenLaunches() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = InterfaceZoom(defaults: defaults) { _ in }
        try run(.zoomIn, on: first)
        try run(.zoomIn, on: first)
        #expect(defaults.integer(forKey: InterfaceZoom.defaultsKey) == 120)

        let applied = Applied()
        let relaunched = InterfaceZoom(defaults: defaults) { applied.zooms.append($0.percent) }
        #expect(relaunched.zoom.percent == 120)
        #expect(applied.zooms == [120], "the design system takes it before any window shows")
        try run(.actualSize, on: relaunched)
        #expect(InterfaceZoom(defaults: defaults) { _ in }.zoom == .actualSize)
    }

    @Test func aZoomKeptByHandTakesTheNearestLevel() throws {
        let (defaults, suite) = try makeDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(1_000, forKey: InterfaceZoom.defaultsKey)
        #expect(InterfaceZoom(defaults: defaults) { _ in }.zoom.percent == 150)
        defaults.set("large", forKey: InterfaceZoom.defaultsKey)
        #expect(InterfaceZoom(defaults: defaults) { _ in }.zoom == .actualSize)
    }
}
