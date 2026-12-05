import Observation
import SwiftUI

/// TextFocus holds whether the text of a chat has the focus, read as it is now wherever it is read
/// from: a state read through a copy of a view gives its value at the last body, so an update
/// running before the next one, as another view takes the focus, would see the text still focused
/// and take the focus back.
@MainActor @Observable public final class TextFocus {
    /// isFocused says the text holds the focus, as the text tells it, or is to take it.
    public var isFocused = false

    public init() {}

    /// binding is whether the text holds the focus, for the text to tell it and ask for it. It asks
    /// only while asks is true, as in the active chat alone, so a chat that just gave its turn to
    /// another never takes the focus back.
    public func binding(asking asks: Bool) -> Binding<Bool> {
        Binding(get: { self.isFocused && asks }, set: { self.isFocused = $0 })
    }
}
