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
                .newChatBeside: "⌘D", .previousChat: "⌥⌘←", .nextChat: "⌥⌘→", .closeChat: "⌘W",
                .toggleInspector: "⌥⌘I", .toggleToolsAndEdits: "⌥⌘E", .actualSize: "⌘0", .zoomIn: "⌘+", .zoomOut: "⌘-",
                .stop: "Esc",
                .rewind: "Esc Esc", .validate: "↩", .cycleMode: "⇧Tab",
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
        #expect(AppShortcut.toggleToolsAndEdits.spokenLabel == "Option Command E")
        #expect(AppShortcut.previousChat.spokenLabel == "Option Command Left Arrow")
        #expect(AppShortcut.nextChat.spokenLabel == "Option Command Right Arrow")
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
        // ⌘W keeps the meaning the Mac gives it: it closes, a chat of a group before the window.
        for shortcut in AppShortcut.allCases where shortcut != .closeChat {
            #expect(!Self.reserved.contains(shortcut.combo), "\(shortcut) takes \(shortcut.label)")
        }
    }

    @Test func theShortcutsOfTheWindowHoldCommandSoTypingNeverTriggersThem() {
        for shortcut in AppShortcut.shortcuts(in: .sessions) + AppShortcut.shortcuts(in: .chats)
            + AppShortcut.shortcuts(in: .view)
        {
            #expect(shortcut.combo.modifiers.contains(.command), "\(shortcut)")
        }
    }

    @Test func theGroupsListEveryShortcutOnceInTheOrderOfTheTable() {
        let listed = AppShortcut.Group.allCases.flatMap(AppShortcut.shortcuts(in:))
        #expect(listed == AppShortcut.allCases)
        #expect(AppShortcut.shortcuts(in: .chat) == [.stop, .rewind, .validate, .cycleMode])
        #expect(
            AppShortcut.shortcuts(in: .view) == [
                .toggleInspector, .toggleToolsAndEdits, .actualSize, .zoomIn, .zoomOut,
            ])
        #expect(AppShortcut.shortcuts(in: .chats) == [.newChatBeside, .previousChat, .nextChat, .closeChat])
        #expect(AppShortcut.allCases.filter(\.isZoom) == [.actualSize, .zoomIn, .zoomOut])
        #expect(Set(AppShortcut.allCases.map(\.title)).count == AppShortcut.allCases.count)
    }

    @Test func theMenuBindsTheCombinationItShows() throws {
        let shortcut = try #require(AppShortcut.previousSession.keyboardShortcut)
        #expect(shortcut.key == .upArrow)
        #expect(shortcut.modifiers == .command)
        #expect(AppShortcut.newSession.keyboardShortcut?.key == KeyEquivalent("n"))
        #expect(AppShortcut.cycleMode.combo.keyboardShortcut.key == .tab)
        #expect(AppShortcut.cycleMode.combo.keyboardShortcut.modifiers == .shift)
        let previousChat = try #require(AppShortcut.previousChat.keyboardShortcut)
        #expect(previousChat.key == .leftArrow)
        #expect(previousChat.modifiers == [.command, .option])
        #expect(AppShortcut.nextChat.keyboardShortcut?.key == .rightArrow)
        #expect(AppShortcut.newChatBeside.keyboardShortcut?.key == KeyEquivalent("d"))
        #expect(AppShortcut.closeChat.combo == KeyCombo(.character("w"), modifiers: .command))
        let inspector = try #require(AppShortcut.toggleInspector.keyboardShortcut)
        #expect(inspector.key == KeyEquivalent("i"))
        #expect(inspector.modifiers == [.command, .option])
        let toolsAndEdits = try #require(AppShortcut.toggleToolsAndEdits.keyboardShortcut)
        #expect(toolsAndEdits.key == KeyEquivalent("e"))
        #expect(toolsAndEdits.modifiers == [.command, .option])
    }

    @Test func theMenuBindsTheKeysOfTheZoom() throws {
        let zoomIn = try #require(AppShortcut.zoomIn.keyboardShortcut)
        #expect(zoomIn.key == KeyEquivalent("+"))
        #expect(zoomIn.modifiers == .command)
        #expect(AppShortcut.zoomOut.keyboardShortcut?.key == KeyEquivalent("-"))
        #expect(AppShortcut.actualSize.keyboardShortcut?.key == KeyEquivalent("0"))
    }

    @Test func commandEqualsZoomsInAsCommandPlusDoesWithoutBeingShown() {
        let equals = KeyCombo(.character("="), modifiers: .command)
        #expect(AppShortcut.aliased(by: equals) == .zoomIn)
        #expect(AppShortcut.aliased(by: KeyCombo(.character("="))) == nil)
        #expect(AppShortcut.aliased(by: AppShortcut.zoomIn.combo) == nil, "the menu binds the shown combination")
        #expect(AppShortcut.allCases.filter { !$0.aliases.isEmpty } == [.zoomIn])
        let bound = Set(AppShortcut.allCases.compactMap { $0.keyboardShortcut == nil ? nil : $0.combo })
        #expect(bound.isDisjoint(with: AppShortcut.allCases.flatMap(\.aliases)))
        #expect(!Self.reserved.contains(equals))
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
        #expect(commands.command(for: .toggleToolsAndEdits) == nil)
        #expect(commands.command(for: .zoomIn) == nil)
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

    @MainActor @Test func theKeysOfTheChatsSideBySideAreNoneOfTheChat() {
        let commands = ChatKeyCommands(stop: {}, rewind: {}, validate: {}, cycleMode: {})
        for shortcut in AppShortcut.shortcuts(in: .chats) {
            #expect(commands.command(for: shortcut) == nil, "\(shortcut)")
        }
    }
}
