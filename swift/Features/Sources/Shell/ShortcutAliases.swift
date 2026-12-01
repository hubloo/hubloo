#if os(macOS)
    import AppKit
    import FeatureCore
    import SwiftUI

    /// ShortcutAliases runs the shortcuts pressed through one of their aliases (`AppShortcut.aliases`),
    /// which no menu item binds: the item of ⌘+ never sees ⌘=, the key = typing no plus sign. It
    /// watches the keys of every window of the app, and lets any other key through.
    @MainActor
    public final class ShortcutAliases {
        private let command: @MainActor (AppShortcut) -> (@MainActor () -> Void)?
        // Read by the deinit, which runs on no actor.
        nonisolated(unsafe) private var monitor: Any?

        /// ShortcutAliases runs what command gives each shortcut, nil while it would do nothing.
        public init(command: @escaping @MainActor (AppShortcut) -> (@MainActor () -> Void)?) {
            self.command = command
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }

        /// start watches the keys of the app.
        public func start() {
            guard monitor == nil else { return }
            // A key that runs a shortcut goes no further: no view types it.
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let ran = MainActor.assumeIsolated {
                    self?.handle(characters: event.charactersIgnoringModifiers, flags: event.modifierFlags) ?? false
                }
                return ran ? nil : event
            }
        }

        /// handle runs the shortcut the key typing characters with flags held is an alias of; returns
        /// whether it ran one.
        func handle(characters: String?, flags: NSEvent.ModifierFlags) -> Bool {
            guard let combo = Self.combo(characters: characters, flags: flags),
                let shortcut = AppShortcut.aliased(by: combo), let run = command(shortcut)
            else { return false }
            run()
            return true
        }

        /// combo is the combination of a key typing characters, with flags held, nil for a key that
        /// types no single character.
        static func combo(characters: String?, flags: NSEvent.ModifierFlags) -> KeyCombo? {
            guard let characters, characters.count == 1, let character = characters.lowercased().first else {
                return nil
            }
            let held: [(NSEvent.ModifierFlags, EventModifiers)] = [
                (.command, .command), (.shift, .shift), (.option, .option), (.control, .control),
            ]
            let modifiers = held.reduce(into: EventModifiers()) { modifiers, pair in
                if flags.contains(pair.0) { modifiers.insert(pair.1) }
            }
            return KeyCombo(.character(character), modifiers: modifiers)
        }
    }
#endif
