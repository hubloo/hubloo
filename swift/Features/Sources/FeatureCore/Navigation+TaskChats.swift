import Foundation
import Kit

/// The chats opened from the tasks, and the way back to where they were opened from.
extension Navigation {
    /// writeIntention opens the chat that writes the intention of the task taskID: the latest one the
    /// lists of store hold, while there is one, else a new one whose agent starts at once.
    public func writeIntention(of taskID: String, in store: Store) {
        let held = store.sessions().first {
            $0.taskID == taskID && $0.taskRole == .chat && $0.taskStart == .intention
        }
        if let held {
            openFromTasks(held.id)
        } else {
            startIntention(of: taskID, in: store.tasks)
        }
    }

    /// startIntention opens the chat of the task taskID of board whose agent starts on its intention at
    /// once. Asked for again before the service answered, it is the same chat, under the same identifier:
    /// the service makes one session.
    public func startIntention(of taskID: String, in board: TaskBoard) {
        let startID = tasks.startIDs[taskID] ?? UUID().uuidString.lowercased()
        guard let chat = TaskChat.intention(of: taskID, in: board, startID: startID), chat != newSessionTask else {
            return
        }
        tasks.startIDs[taskID] = startID
        startNewSession(for: chat)
    }

    /// endStart tells that the service answered for chat, whose agent starts on its own: asked for
    /// again, it is another one.
    public func endStart(of chat: TaskChat) {
        if tasks.startIDs[chat.task.id] == chat.startID { tasks.startIDs[chat.task.id] = nil }
    }

    /// refuseStart says message, why chat has no session, on the page it was asked from, which shows
    /// again unless the user left the chat meanwhile.
    public func refuseStart(of chat: TaskChat, saying message: String) {
        tasks.failure = message
        if newSessionTask == chat { tasks.isShown = true }
    }

    /// openTask shows the page of the task taskID, of the space spaceID.
    public func openTask(_ taskID: String, in spaceID: String) {
        tasks.isShown = true
        tasks.openSpace(spaceID)
        tasks.open(taskID)
    }

    /// openFromTasks shows the session sessionID, a chat of a task, which Escape then leaves for the
    /// place the tasks showed (returnToTasks).
    public func openFromTasks(_ sessionID: String) {
        open(sessionID)
        tasks.openedChatID = sessionID
    }

    /// returnToTasks takes an Escape the chat of the session sessionID had no use for: it shows the
    /// tasks again where they were, when that chat was opened from them, once pause went without a
    /// second press, which starts the rewind. It says whether it took the key.
    @discardableResult
    public func returnToTasks(from sessionID: String, after pause: Duration) -> Bool {
        guard tasks.openedChatID == sessionID else { return false }
        tasks.returning = Task { [weak self] in
            try? await Task.sleep(for: pause)
            guard !Task.isCancelled, let self, self.tasks.openedChatID == sessionID else { return }
            self.tasks.isShown = true
        }
        return true
    }

    /// stayInChat gives up the way back an Escape started: another key came.
    public func stayInChat() {
        tasks.returning?.cancel()
        tasks.returning = nil
    }
}
