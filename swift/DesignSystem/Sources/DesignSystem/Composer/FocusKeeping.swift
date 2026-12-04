#if canImport(AppKit)
    import AppKit

    /// FocusKeeping is a view that may keep the focus of its window as the window takes the keys
    /// again, rather than give it back to the text of a composer.
    @MainActor
    public protocol FocusKeeping: AnyObject {
        /// Whether the view keeps the focus, as a conversation holding a selection does.
        var keepsFocus: Bool { get }
    }

    extension InputScrollView {
        /// Whether holder keeps the focus of its window as the window takes the keys again, rather
        /// than give it to text: text itself, another text being edited (the search, a title being
        /// renamed, a field of a question) or holding a selection (a text of SwiftUI the reader
        /// selected, as an output), or a view that keeps it.
        static func keepsFocus(_ holder: NSResponder?, from text: NSTextView) -> Bool {
            if holder === text { return true }
            if let other = holder as? NSTextView, other.isEditable || other.selectedRange().length > 0 { return true }
            return (holder as? FocusKeeping)?.keepsFocus ?? false
        }
    }
#endif
