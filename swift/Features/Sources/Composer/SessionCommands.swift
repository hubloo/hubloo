import Kit

/// SessionCommands are the commands the session screens send. The Store sends them to the service
/// of the session; the tests record them. None changes what the screens show: the events of the
/// service do.
@MainActor
public protocol SessionCommands: AnyObject {
    /// Sends a message to the agent; now interrupts it to read the message at once.
    func sendMessage(_ sessionID: String, text: String, now: Bool) async throws
    /// Stops what the agent does.
    func interrupt(_ sessionID: String) async throws
    /// Answers the question requestID of the agent.
    func answerPermission(
        _ sessionID: String, requestID: String, allow: Bool, always: Bool, message: String
    ) async throws
    /// Changes what is given of the title, the model, the effort and the permission mode.
    func updateSession(
        _ sessionID: String, title: String?, model: String?, effort: String?, permissionMode: String?
    ) async throws
}

extension Store: SessionCommands {}
