import SwiftUI

/// KeyCombo is a key and the modifiers held with it, which the menu bar binds and the settings write
/// the way the Mac writes them.
public struct KeyCombo: Hashable, Sendable {
    /// Key is the key pressed with the modifiers.
    public enum Key: Hashable, Sendable {
        /// A key that types a character, written in capitals: "N".
        case character(Character)
        case upArrow
        case downArrow
        case escape
        case `return`
        case tab
    }

    /// key is the key pressed.
    public let key: Key
    /// modifiers are the keys held with it.
    public let modifiers: EventModifiers

    /// KeyCombo is key with modifiers.
    public init(_ key: Key, modifiers: EventModifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    public static func == (lhs: KeyCombo, rhs: KeyCombo) -> Bool {
        lhs.key == rhs.key && lhs.modifiers.rawValue == rhs.modifiers.rawValue
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(key)
        hasher.combine(modifiers.rawValue)
    }

    /// label writes the combination as the menus of the Mac do: the modifiers in the order ⌃⌥⇧⌘,
    /// then the key.
    public var label: String {
        let order: [(EventModifiers, String)] = [(.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
        let prefix = order.filter { modifiers.contains($0.0) }.map(\.1).joined()
        return prefix + keyLabel
    }

    private var keyLabel: String {
        switch key {
        case .character(let character): String(character).uppercased()
        case .upArrow: "↑"
        case .downArrow: "↓"
        case .escape: "Échap"
        case .return: "↩"
        case .tab: "Tab"
        }
    }

    /// spokenLabel says the combination in words, as VoiceOver reads it: "Commande N".
    public var spokenLabel: String {
        let order: [(EventModifiers, String)] = [
            (.control, "Contrôle"), (.option, "Option"), (.shift, "Maj"), (.command, "Commande"),
        ]
        return (order.filter { modifiers.contains($0.0) }.map(\.1) + [spokenKey]).joined(separator: " ")
    }

    private var spokenKey: String {
        switch key {
        case .character(let character): String(character).uppercased()
        case .upArrow: "Flèche haut"
        case .downArrow: "Flèche bas"
        case .escape: "Échap"
        case .return: "Retour"
        case .tab: "Tab"
        }
    }

    /// keyboardShortcut is the combination as the menu bar binds it.
    public var keyboardShortcut: KeyboardShortcut {
        let equivalent: KeyEquivalent =
            switch key {
            case .character(let character): KeyEquivalent(character)
            case .upArrow: .upArrow
            case .downArrow: .downArrow
            case .escape: .escape
            case .return: .return
            case .tab: .tab
            }
        return KeyboardShortcut(equivalent, modifiers: modifiers)
    }
}

/// AppShortcut is a keyboard shortcut of the app. The menu bar binds them and the settings list them
/// from this one table, so a shortcut is never shown without working, nor works without being shown.
public enum AppShortcut: String, CaseIterable, Identifiable, Sendable {
    case newSession
    case search
    case previousSession
    case nextSession
    case stop
    case rewind
    case validate
    case cycleMode

    /// Group is where a shortcut acts, which is also the group the settings list it in.
    public enum Group: CaseIterable, Sendable {
        /// Anywhere in the window: the sessions and the sidebar.
        case sessions
        /// In the chat of the open session, while it can take the key.
        case chat

        /// title is the title of the group in the settings.
        public var title: String {
            switch self {
            case .sessions: "Sessions"
            case .chat: "Dans le chat"
            }
        }
    }

    public var id: String { rawValue }

    /// title names what the shortcut does, in the menu and in the settings.
    public var title: String {
        switch self {
        case .newSession: "Nouvelle session"
        case .search: "Rechercher"
        case .previousSession: "Session précédente"
        case .nextSession: "Session suivante"
        case .stop: "Arrêter Claude et envoyer les messages en attente"
        case .rewind: "Revenir à un message"
        case .validate: "Autoriser / valider"
        case .cycleMode: "Changer de mode"
        }
    }

    /// group is where the shortcut acts.
    public var group: Group {
        switch self {
        case .newSession, .search, .previousSession, .nextSession: .sessions
        case .stop, .rewind, .validate, .cycleMode: .chat
        }
    }

    /// combo is the key the shortcut presses.
    public var combo: KeyCombo {
        switch self {
        case .newSession: KeyCombo(.character("n"), modifiers: .command)
        case .search: KeyCombo(.character("k"), modifiers: .command)
        case .previousSession: KeyCombo(.upArrow, modifiers: .command)
        case .nextSession: KeyCombo(.downArrow, modifiers: .command)
        case .stop, .rewind: KeyCombo(.escape)
        case .validate: KeyCombo(.return)
        case .cycleMode: KeyCombo(.tab, modifiers: .shift)
        }
    }

    /// presses is how many times in a row the combination is pressed: the rewind takes Escape twice.
    public var presses: Int {
        self == .rewind ? 2 : 1
    }

    /// label writes the shortcut, each press of the combination after the other: "Échap Échap".
    public var label: String {
        Array(repeating: combo.label, count: presses).joined(separator: " ")
    }

    /// spokenLabel says the shortcut in words, each press after the other: "Échap, Échap".
    public var spokenLabel: String {
        Array(repeating: combo.spokenLabel, count: presses).joined(separator: ", ")
    }

    /// isListedOnly tells a shortcut the menu shows without binding its key: the keys of the chat,
    /// which the view with the focus reads itself. Bound in the menu, they would also fire from
    /// another window of the app (a confirmation, a popover, a file panel) and take its Escape,
    /// Return or ⇧Tab.
    public var isListedOnly: Bool {
        group == .chat
    }

    /// keyboardShortcut is what the menu bar binds, nil for a shortcut listed only.
    public var keyboardShortcut: KeyboardShortcut? {
        isListedOnly || presses > 1 ? nil : combo.keyboardShortcut
    }

    /// shortcuts are the shortcuts of group, in the order of the table.
    public static func shortcuts(in group: Group) -> [AppShortcut] {
        allCases.filter { $0.group == group }
    }
}

/// ChatKeyCommands are what the chat of the session in front offers the menu bar: each command is
/// nil while it would do nothing there, which disables its menu item and leaves its key to the view
/// that has the focus.
public struct ChatKeyCommands {
    /// stop stops the agent and sends the messages waiting for it.
    public var stop: (@MainActor () -> Void)?
    /// rewind starts the rewind.
    public var rewind: (@MainActor () -> Void)?
    /// validate gives the primary answer to the question that blocks the composer.
    public var validate: (@MainActor () -> Void)?
    /// cycleMode moves the session to the next permission mode.
    public var cycleMode: (@MainActor () -> Void)?

    /// ChatKeyCommands offers the given commands.
    public init(
        stop: (@MainActor () -> Void)? = nil, rewind: (@MainActor () -> Void)? = nil,
        validate: (@MainActor () -> Void)? = nil,
        cycleMode: (@MainActor () -> Void)? = nil
    ) {
        self.stop = stop
        self.rewind = rewind
        self.validate = validate
        self.cycleMode = cycleMode
    }

    /// command is the command of shortcut, nil for a shortcut that is not one of the chat.
    public func command(for shortcut: AppShortcut) -> (@MainActor () -> Void)? {
        switch shortcut {
        case .stop: stop
        case .rewind: rewind
        case .validate: validate
        case .cycleMode: cycleMode
        case .newSession, .search, .previousSession, .nextSession: nil
        }
    }

    /// merging fills the commands this one lacks with those of other.
    public func merging(_ other: ChatKeyCommands?) -> ChatKeyCommands {
        guard let other else { return self }
        return ChatKeyCommands(
            stop: stop ?? other.stop, rewind: rewind ?? other.rewind, validate: validate ?? other.validate,
            cycleMode: cycleMode ?? other.cycleMode)
    }
}

extension FocusedValues {
    /// chatKeyCommands are the commands of the composer that has the focus.
    @Entry public var chatKeyCommands: ChatKeyCommands?
    /// chatDockCommands are the commands of the dock that blocks the composer of the window in front,
    /// wherever the focus is: its buttons already answer their keys from anywhere in the window.
    @Entry public var chatDockCommands: ChatKeyCommands?
}
