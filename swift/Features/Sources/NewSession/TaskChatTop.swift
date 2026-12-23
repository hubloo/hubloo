import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// TaskChatTop is the top of a new chat of a task: the name of the task as its title, then what the app
/// says of it, where the chat of its session lays its own title and its first row. That is no message:
/// nothing in it is selected, nor takes the focus from the composer.
struct TaskChatTop: View {
    /// Content is what the top of a new chat of a task shows.
    struct Content {
        /// title is the name of the task.
        let title: String
        /// opening is what the app says of the task; nil where the agent starts without a word of the
        /// user, as the message of the service that starts it then opens the chat.
        let opening: TaskOpening?

        /// Content is what the top of chat shows, nil while board does not hold its task.
        @MainActor
        init?(of chat: TaskChat, in board: TaskBoard) {
            guard let opening = TaskOpening(of: chat.task.id, in: board) else { return nil }
            title = opening.title
            self.opening = chat.startID == nil ? opening : nil
        }
    }

    let content: Content
    @Environment(\.titleBarTopInset) private var titleBarTopInset
    @Environment(\.titleBarTrailingInset) private var titleBarTrailingInset

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: content.title)
                .textStyle(.sectionTitle)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
                .layoutMark(.chatTitle)
                .frame(height: Size.profileBlock)
                .padding(.vertical, titleBarTopInset)
                // The sides of the chat are around the whole of it already.
                .padding(.trailing, max(titleBarTrailingInset - Spacing.chatSide, 0))
            if let opening = content.opening {
                AgentText(opening.text())
                    .padding(.top, Spacing.xl)
            }
        }
        .allowsHitTesting(false)
    }
}

/// ChatTitleRoom is the room of the title of the chat, with its paddings, over the message a new session
/// sends.
struct ChatTitleRoom: View {
    var body: some View {
        Text(verbatim: " ")
            .textStyle(.heading)
            .hidden()
            .padding(.top, Spacing.l)
            .padding(.bottom, Spacing.m)
    }
}
