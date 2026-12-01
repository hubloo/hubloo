import SwiftUI
import Testing

@testable import FeatureCore

@Suite struct ShortcutsTests {
    /// The shortcuts the Mac or its text fields already give a meaning to, which the app must leave
    /// alone.
    private static let reserved: [KeyCombo] =
        [
            "q", "w", "h", "m", ",", "c", "v", "x", "a", "z", "f", "g", "p", "s", "o", "t", "`", ".", "?", "e", "j",
        ].map { KeyCombo(.character($0), modifiers: .command) } + [
            KeyCombo(.character("z"), modifiers: [.command, .shift]),
            KeyCombo(.character("h"), modifiers: [.command, .option]),
            KeyCombo(.character("f"), modifiers: [.command, .control]),
            KeyCombo(.character("q"), modifiers: [.command, .control]),
            KeyCombo(.tab, modifiers: .command),
            KeyCombo(.character(" "), modifiers: .command),
            KeyCombo(.tab),
        ]

    @Test func theLabelsAreTheOnesTheSettingsAndTheMenusShow() {
        let labels = Dictionary(uniqueKeysWithValues: AppShortcut.allCases.map { ($0, $0.label) })
        #expect(
            labels == [
                .newSession: "⌘N", .search: "⌘K", .previousSession: "⌘↑", .nextSession: "⌘↓",
                .toggleInspector: "⌥⌘I", .stop: "Esc", .rewind: "Esc Esc", .validate: "↩", .cycleMode: "⇧Tab",
            ])
    }

    @Test func theModifiersFollowTheOrderOfTheMenusOfTheMac() {
        let combo = KeyCombo(.character("p"), modifiers: [.command, .shift, .option, .control])
        #expect(combo.label == "⌃⌥⇧⌘P")
        #expect(combo.spokenLabel == "Control Option Shift Command P")
    }

    @Test func voiceOverReadsTheShortcutsInWords() {
        #expect(AppShortcut.newSession.spokenLabel == "Command N")
        #expect(AppShortcut.previousSession.spokenLabel == "Command Up Arrow")
        #expect(AppShortcut.toggleInspector.spokenLabel == "Option Command I")
        #expect(AppShortcut.rewind.spokenLabel == "Escape, Escape")
        #expect(AppShortcut.validate.spokenLabel == "Return")
        #expect(AppShortcut.cycleMode.spokenLabel == "Shift Tab")
    }

    @Test func noTwoShortcutsTheMenuBindsShareAKey() {
        let bound = AppShortcut.allCases.filter { $0.keyboardShortcut != nil }.map(\.combo)
        #expect(Set(bound).count == bound.count)
    }

    @Test func theKeysOfTheChatAreListedButNeverBoundInTheMenu() {
        let listed = AppShortcut.allCases.filter(\.isListedOnly)
        #expect(listed == AppShortcut.shortcuts(in: .chat))
        #expect(listed.allSatisfy { $0.keyboardShortcut == nil })
        #expect(AppShortcut.shortcuts(in: .sessions).allSatisfy { $0.keyboardShortcut != nil })
        #expect(AppShortcut.shortcuts(in: .view).allSatisfy { $0.keyboardShortcut != nil })
        #expect(AppShortcut.validate.label == "↩")
    }

    @Test func noShortcutTakesOneOfTheMac() {
        for shortcut in AppShortcut.allCases {
            #expect(!Self.reserved.contains(shortcut.combo), "\(shortcut) takes \(shortcut.label)")
        }
    }

    @Test func theShortcutsOfTheWindowHoldCommandSoTypingNeverTriggersThem() {
        for shortcut in AppShortcut.shortcuts(in: .sessions) + AppShortcut.shortcuts(in: .view) {
            #expect(shortcut.combo.modifiers.contains(.command), "\(shortcut)")
        }
    }

    @Test func theGroupsListEveryShortcutOnceInTheOrderOfTheTable() {
        let listed = AppShortcut.Group.allCases.flatMap(AppShortcut.shortcuts(in:))
        #expect(listed == AppShortcut.allCases)
        #expect(AppShortcut.shortcuts(in: .chat) == [.stop, .rewind, .validate, .cycleMode])
        #expect(AppShortcut.shortcuts(in: .view) == [.toggleInspector])
        #expect(Set(AppShortcut.allCases.map(\.title)).count == AppShortcut.allCases.count)
    }

    @Test func theMenuBindsTheCombinationItShows() throws {
        let shortcut = try #require(AppShortcut.previousSession.keyboardShortcut)
        #expect(shortcut.key == .upArrow)
        #expect(shortcut.modifiers == .command)
        #expect(AppShortcut.newSession.keyboardShortcut?.key == KeyEquivalent("n"))
        #expect(AppShortcut.cycleMode.combo.keyboardShortcut.key == .tab)
        #expect(AppShortcut.cycleMode.combo.keyboardShortcut.modifiers == .shift)
        let inspector = try #require(AppShortcut.toggleInspector.keyboardShortcut)
        #expect(inspector.key == KeyEquivalent("i"))
        #expect(inspector.modifiers == [.command, .option])
    }

    @MainActor @Test func theChatCommandsAnswerTheirShortcutsOnly() {
        var ran: [String] = []
        let commands = ChatKeyCommands(stop: { ran.append("stop") }, cycleMode: { ran.append("mode") })
        commands.command(for: .stop)?()
        commands.command(for: .cycleMode)?()
        #expect(ran == ["stop", "mode"])
        #expect(commands.command(for: .rewind) == nil)
        #expect(commands.command(for: .validate) == nil)
        #expect(commands.command(for: .newSession) == nil)
        #expect(commands.command(for: .toggleInspector) == nil)
    }

    @MainActor @Test func theCommandsOfTheFocusComeBeforeThoseOfTheDock() {
        var ran: [String] = []
        let focused = ChatKeyCommands(cycleMode: { ran.append("focused") })
        let dock = ChatKeyCommands(validate: { ran.append("dock") }, cycleMode: { ran.append("dock mode") })
        let merged = focused.merging(dock)
        merged.cycleMode?()
        merged.validate?()
        #expect(ran == ["focused", "dock"])
        #expect(merged.stop == nil)
        #expect(focused.merging(nil).validate == nil)
    }
}
