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
        case leftArrow
        case rightArrow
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
        case .leftArrow: "←"
        case .rightArrow: "→"
        case .escape: String(localized: "Esc", bundle: #bundle)
        case .return: "↩"
        case .tab: "Tab"
        }
    }

    /// spokenLabel says the combination in words, as VoiceOver reads it: "Command N".
    public var spokenLabel: String {
        let order: [(EventModifiers, String)] = [
            (.control, String(localized: "Control", bundle: #bundle)),
            (.option, String(localized: "Option", bundle: #bundle)),
            (.shift, String(localized: "Shift", bundle: #bundle)),
            (.command, String(localized: "Command", bundle: #bundle)),
        ]
        return (order.filter { modifiers.contains($0.0) }.map(\.1) + [spokenKey]).joined(separator: " ")
    }

    private var spokenKey: String {
        switch key {
        case .character(let character): String(character).uppercased()
        case .upArrow: String(localized: "Up Arrow", bundle: #bundle)
        case .downArrow: String(localized: "Down Arrow", bundle: #bundle)
        case .leftArrow: String(localized: "Left Arrow", bundle: #bundle)
        case .rightArrow: String(localized: "Right Arrow", bundle: #bundle)
        case .escape: String(localized: "Escape", bundle: #bundle)
        case .return: String(localized: "Return", bundle: #bundle)
        case .tab: String(localized: "Tab", bundle: #bundle)
        }
    }

    /// keyboardShortcut is the combination as the menu bar binds it.
    public var keyboardShortcut: KeyboardShortcut {
        let equivalent: KeyEquivalent =
            switch key {
            case .character(let character): KeyEquivalent(character)
            case .upArrow: .upArrow
            case .downArrow: .downArrow
            case .leftArrow: .leftArrow
            case .rightArrow: .rightArrow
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
    case newChatBeside
    case previousChat
    case nextChat
    case closeChat
    case toggleInspector
    case toggleToolsAndEdits
    case actualSize
    case zoomIn
    case zoomOut
    case stop
    case rewind
    case validate
    case cycleMode

    /// Group is where a shortcut acts, which is also the group the settings list it in.
    public enum Group: CaseIterable, Sendable {
        /// Anywhere in the window: the sessions and the sidebar.
        case sessions
        /// Anywhere in the window: the chats shown side by side.
        case chats
        /// Anywhere in the window: what the window shows, as the View menu holds it.
        case view
        /// In the chat of the open session, while it can take the key.
        case chat

        /// title is the title of the group in the settings.
        public var title: String {
            switch self {
            case .sessions: String(localized: "Sessions", bundle: #bundle)
            case .chats: String(localized: "Chats side by side", bundle: #bundle)
            case .view: String(localized: "View", bundle: #bundle)
            case .chat: String(localized: "In the chat", bundle: #bundle)
            }
        }
    }

    public var id: String { rawValue }

    /// title names what the shortcut does, in the menu and in the settings.
    public var title: String {
        switch self {
        case .newSession: String(localized: "New Session", bundle: #bundle)
        case .search: String(localized: "Search", bundle: #bundle)
        case .previousSession: String(localized: "Previous Session", bundle: #bundle)
        case .nextSession: String(localized: "Next Session", bundle: #bundle)
        case .newChatBeside: String(localized: "New Chat Beside", bundle: #bundle)
        case .previousChat: String(localized: "Previous Chat", bundle: #bundle)
        case .nextChat: String(localized: "Next Chat", bundle: #bundle)
        case .closeChat: String(localized: "Close Chat or Window", bundle: #bundle)
        case .toggleInspector: String(localized: "Show or Hide Inspector", bundle: #bundle)
        case .toggleToolsAndEdits: String(localized: "Show or Hide Tools and Edits", bundle: #bundle)
        case .actualSize: String(localized: "Actual Size", bundle: #bundle)
        case .zoomIn: String(localized: "Zoom In", bundle: #bundle)
        case .zoomOut: String(localized: "Zoom Out", bundle: #bundle)
        case .stop: String(localized: "Stop Claude and Send the Waiting Messages", bundle: #bundle)
        case .rewind: String(localized: "Go Back to a Message", bundle: #bundle)
        case .validate: String(localized: "Allow / Confirm", bundle: #bundle)
        case .cycleMode: String(localized: "Change Mode", bundle: #bundle)
        }
    }

    /// group is where the shortcut acts.
    public var group: Group {
        switch self {
        case .newSession, .search, .previousSession, .nextSession: .sessions
        case .newChatBeside, .previousChat, .nextChat, .closeChat: .chats
        case .toggleInspector, .toggleToolsAndEdits, .actualSize, .zoomIn, .zoomOut: .view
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
        case .newChatBeside: KeyCombo(.character("d"), modifiers: .command)
        case .previousChat: KeyCombo(.leftArrow, modifiers: [.command, .option])
        case .nextChat: KeyCombo(.rightArrow, modifiers: [.command, .option])
        case .closeChat: KeyCombo(.character("w"), modifiers: .command)
        case .toggleInspector: KeyCombo(.character("i"), modifiers: [.command, .option])
        case .toggleToolsAndEdits: KeyCombo(.character("e"), modifiers: [.command, .option])
        case .actualSize: KeyCombo(.character("0"), modifiers: .command)
        case .zoomIn: KeyCombo(.character("+"), modifiers: .command)
        case .zoomOut: KeyCombo(.character("-"), modifiers: .command)
        case .stop, .rewind: KeyCombo(.escape)
        case .validate: KeyCombo(.return)
        case .cycleMode: KeyCombo(.tab, modifiers: .shift)
        }
    }

    /// isZoom tells the shortcuts of the zoom, which the View menu sets apart.
    public var isZoom: Bool {
        self == .actualSize || self == .zoomIn || self == .zoomOut
    }

    /// aliases are the other combinations that run the shortcut, which neither the menu nor the
    /// settings show: ⌘= zooms in as ⌘+ does, the plus sign sharing its key with = on most
    /// keyboards, as in the apps of the Mac.
    public var aliases: [KeyCombo] {
        self == .zoomIn ? [KeyCombo(.character("="), modifiers: .command)] : []
    }

    /// aliased returns the shortcut combo is an alias of, nil when it is none.
    public static func aliased(by combo: KeyCombo) -> AppShortcut? {
        allCases.first { $0.aliases.contains(combo) }
    }

    /// presses is how many times in a row the combination is pressed: the rewind takes Escape twice.
    public var presses: Int {
        self == .rewind ? 2 : 1
    }

    /// label writes the shortcut, each press of the combination after the other: "Esc Esc".
    public var label: String {
        Array(repeating: combo.label, count: presses).joined(separator: " ")
    }

    /// spokenLabel says the shortcut in words, each press after the other: "Escape, Escape".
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
        case .newSession, .search, .previousSession, .nextSession, .newChatBeside, .previousChat, .nextChat,
            .closeChat, .toggleInspector, .toggleToolsAndEdits, .actualSize, .zoomIn, .zoomOut:
            nil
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

/// ChatColumnCommands are what the main window offers the menu bar for its chats side by side, while
/// it is in front: each command is nil while it would do nothing there.
public struct ChatColumnCommands {
    /// newChatBeside opens a new chat beside the active one, nil without a session open.
    public var newChatBeside: (@MainActor () -> Void)?
    /// previousChat and nextChat make the chat before or after the active one active, nil at an end.
    public var previousChat: (@MainActor () -> Void)?
    public var nextChat: (@MainActor () -> Void)?
    /// closeChat takes the active chat out of its group, or closes the chat beside not yet sent; nil
    /// where ⌘W closes the window.
    public var closeChat: (@MainActor () -> Void)?

    /// ChatColumnCommands offers the given commands.
    public init(
        newChatBeside: (@MainActor () -> Void)? = nil, previousChat: (@MainActor () -> Void)? = nil,
        nextChat: (@MainActor () -> Void)? = nil, closeChat: (@MainActor () -> Void)? = nil
    ) {
        self.newChatBeside = newChatBeside
        self.previousChat = previousChat
        self.nextChat = nextChat
        self.closeChat = closeChat
    }
}

/// InspectorCommand is what the window in front offers the View menu for its last column, the
/// inspector of a session or the small chat of a task: whether it shows, and the toggle. The window
/// offers none where it has no such column, as on the new session.
public struct InspectorCommand {
    /// isTaskChat says the column is the small chat beside the page of a task.
    public var isTaskChat: Bool
    /// isShown says the inspector shows, so the menu offers to hide it.
    public var isShown: Bool
    /// isEnabled says the toggle can run: an inspector hidden for want of room, which the screen
    /// cannot give it, cannot show.
    public var isEnabled: Bool
    /// toggle hides the inspector, or shows it again.
    public var toggle: @MainActor () -> Void

    /// InspectorCommand offers toggle for an inspector shown or not, or the small chat of a task,
    /// while isEnabled.
    public init(
        isShown: Bool, isEnabled: Bool = true, isTaskChat: Bool = false, toggle: @escaping @MainActor () -> Void
    ) {
        self.isTaskChat = isTaskChat
        self.isShown = isShown
        self.isEnabled = isEnabled
        self.toggle = toggle
    }

    /// of is the command of the window navigation drives, nil on the new session.
    @MainActor
    public static func of(_ navigation: Navigation) -> InspectorCommand? {
        guard let column = navigation.sideColumn else { return nil }
        return InspectorCommand(isShown: navigation.isSideColumnShown, isTaskChat: column != .inspector) {
            navigation.toggleInspector()
        }
    }
}

extension FocusedValues {
    /// inspectorCommand is the command of the inspector of the window in front, wherever its focus
    /// is.
    @Entry public var inspectorCommand: InspectorCommand?
    /// chatColumnCommands are the commands of the chats side by side of the main window, while it is
    /// in front.
    @Entry public var chatColumnCommands: ChatColumnCommands?
    /// chatKeyCommands are the commands of the composer that has the focus.
    @Entry public var chatKeyCommands: ChatKeyCommands?
    /// chatDockCommands are the commands of the dock that blocks the composer of the window in front,
    /// wherever the focus is: its buttons already answer their keys from anywhere in the window.
    @Entry public var chatDockCommands: ChatKeyCommands?
}
