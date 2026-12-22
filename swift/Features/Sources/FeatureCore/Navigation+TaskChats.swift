import Kit

/// The chats opened from the tasks, and the way back to where they were opened from.
extension Navigation {
    /// openFromTasks shows the session sessionID, a chat of a task, which Escape then leaves for the
    /// place the tasks showed (returnToTasks).
    public func openFromTasks(_ sessionID: String) {
        open(sessionID)
        tasks.openedChatID = sessionID
    }

    /// openWork shows the work on a sub-task, as its card does: the chat that does it once there is one,
    /// else its page, which the sidebar opens either way.
    public func openWork(on subtask: Hubloo_V1_Task) {
        if subtask.sessionID.isEmpty {
            tasks.open(subtask.id)
        } else {
            openFromTasks(subtask.sessionID)
        }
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
