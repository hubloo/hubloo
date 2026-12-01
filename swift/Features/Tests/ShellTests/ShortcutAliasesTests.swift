import AppKit
import DesignSystem
import FeatureCore
import SwiftUI
import Testing

@testable import Shell

@MainActor @Suite struct ShortcutAliasesTests {
    @Test func readsTheCombinationOfAKey() {
        #expect(
            ShortcutAliases.combo(characters: "=", flags: .command) == KeyCombo(.character("="), modifiers: .command))
        #expect(
            ShortcutAliases.combo(characters: "N", flags: [.command, .shift, .capsLock])
                == KeyCombo(.character("n"), modifiers: [.command, .shift]))
        #expect(ShortcutAliases.combo(characters: nil, flags: .command) == nil)
        #expect(ShortcutAliases.combo(characters: "", flags: .command) == nil)
    }

    @Test func commandEqualsRunsTheZoomInOfTheMenu() {
        var ran: [AppShortcut] = []
        let aliases = ShortcutAliases { shortcut in { ran.append(shortcut) } }
        #expect(aliases.handle(characters: "=", flags: .command))
        #expect(ran == [.zoomIn])
    }

    @Test func letsEveryOtherKeyThrough() {
        var ran: [AppShortcut] = []
        let aliases = ShortcutAliases { shortcut in { ran.append(shortcut) } }
        #expect(!aliases.handle(characters: "=", flags: []), "typing = types it")
        #expect(!aliases.handle(characters: "=", flags: [.command, .option]))
        #expect(!aliases.handle(characters: "+", flags: .command), "the menu binds ⌘+ itself")
        #expect(!aliases.handle(characters: "n", flags: .command))
        #expect(ran.isEmpty)
    }

    @Test func letsTheKeyThroughWhenTheZoomIsAtItsLargest() {
        let zoom = InterfaceZoom { _ in }
        for _ in 0..<Zoom.levels.count { zoom.command(for: .zoomIn)?() }
        let aliases = ShortcutAliases { zoom.command(for: $0) }
        #expect(!aliases.handle(characters: "=", flags: .command))
    }

    @Test func zoomsTheInterfaceThroughTheModelOfTheZoom() {
        var applied: [Int] = []
        let zoom = InterfaceZoom { applied.append($0.percent) }
        let aliases = ShortcutAliases { zoom.command(for: $0) }
        #expect(aliases.handle(characters: "=", flags: .command))
        #expect(zoom.zoom.percent == 110)
        #expect(applied == [100, 110])
    }
}
