import FeatureCore
import Foundation
import Kit

/// The chat the user opened from a task: the app says at its top which task it is about, unless the
/// service opens it with a message, and the chat has the name of the task until its agent gives it one.
extension ChatModel {
    /// The title the agent gave the session; before it did, the name of the task the chat was opened
    /// for, or the title of an unnamed session as the sidebar shows it.
    public var title: String {
        guard let session = store.session(sessionID) else { return SessionPresentation.untitled }
        if session.title.isEmpty, session.taskRole == .chat,
            let task = TaskOpening(of: session.taskID, in: store.tasks)
        {
            return task.title
        }
        return SessionPresentation.title(of: session)
    }

    /// What the app says at the top of the conversation, above its first message: nothing before the
    /// first message is held, so that it never stands above a gap, nor in the chat of a sub-agent.
    var opening: TaskOpening? {
        guard openedAgent == nil, let session = store.session(sessionID), hasLoaded, !hasOlderItems else {
            return nil
        }
        return TaskOpening(of: session, in: store.tasks)
    }
}
