import FeatureCore
import SwiftUI

#if os(macOS)
    import AppKit

    /// SessionStep runs ⌘↑ and ⌘↓, which the menu takes before any view: they step through the
    /// sidebar, unless the text with the focus holds something, a composer, the field of a new
    /// session or of a chat beside, the search, a title being renamed. That text then moves its caret
    /// to its start or its end, as any text of the Mac does with them, so a draft never leaves with
    /// the chat it is written in. An empty text has nowhere to move: the sidebar steps.
    @MainActor
    enum SessionStep {
        /// run takes ⌘↑ or ⌘↓, as direction says, in window, the window in front.
        static func run(_ direction: Navigation.Direction, navigation: Navigation, in window: NSWindow?) {
            if movesCaret(direction, in: window) { return }
            navigation.step(direction)
        }

        /// movesCaret moves the caret of the text that has the focus of window to its start or its end
        /// when it holds something, through the commands of the text, and says whether it did.
        static func movesCaret(_ direction: Navigation.Direction, in window: NSWindow?) -> Bool {
            guard let text = window?.firstResponder as? NSTextView, !text.string.isEmpty else { return false }
            let command =
                direction == .previous
                ? #selector(NSResponder.moveToBeginningOfDocument(_:)) : #selector(NSResponder.moveToEndOfDocument(_:))
            text.doCommand(by: command)
            return true
        }
    }
#endif
