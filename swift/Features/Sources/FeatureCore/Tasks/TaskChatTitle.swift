import DesignSystem
import SwiftUI

/// TaskChatTitle is the title of the small chat beside the page of a task, which says what the chat is
/// for: the twin of "Session" at the top of the inspector, in the same column. It is the same before
/// the first message and after, so it stays still as the chat takes over from the empty one.
public struct TaskChatTitle: View {
    /// TaskChatTitle is the same for every task.
    public init() {}

    public var body: some View {
        // A label alone: a click on it is the window's, to drag it, and a double click fills the screen.
        Text("Edit the task", bundle: #bundle)
            .textStyle(.sectionTitle)
            .lineLimit(1)
            .truncationMode(.tail)
            .allowsHitTesting(false)
            .accessibilityAddTraits(.isHeader)
            .layoutMark(.taskChatTitle)
    }
}
