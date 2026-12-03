import Kit

/// SessionCommands are the commands the session screens send. The Store sends them to the service
/// of the session; the tests record them. None changes what the screens show: the events of the
/// service do.
@MainActor
public protocol SessionCommands: AnyObject {
    /// Sends a message and its images to the agent; now interrupts it to read the message at once.
    func sendMessage(_ sessionID: String, text: String, images: [MessageImage], now: Bool) async throws
    /// Sends a message with the snapshot of the settings of the user, which a session imported from
    /// the history takes when the message relaunches it.
    func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], now: Bool, snapshot: SessionSnapshot?
    ) async throws
    /// Sends a message, with the snapshot of the settings a relaunch takes, under the identifier the
    /// composer gave it: sent again under the same one, as after a failure, the service takes it once.
    func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], snapshot: SessionSnapshot?, clientMessageID: String?
    ) async throws
    /// Takes a message of the user out of the queue of the agent, before the agent takes it, and
    /// returns whether it did: false when the agent took it first.
    func withdrawMessage(_ sessionID: String, clientMessageID: String) async throws -> Bool
    /// Takes the images of a message sent while the agent worked, as they were sent; none once the
    /// agent took it, or when it carried none.
    func takeImagesSent(_ sessionID: String, clientMessageID: String) -> [MessageImage]
    /// Stops what the agent does; the messages waiting in its queue come next.
    func interrupt(_ sessionID: String) async throws
    /// Answers a tool the agent asks to run: allow runs it, always allows it from now on, message
    /// says why it is refused.
    func answerPermission(_ sessionID: String, requestID: String, allow: Bool, always: Bool, message: String)
        async throws
    /// Answers the questions the agent asked.
    func answerQuestions(_ sessionID: String, requestID: String, answers: [Hubloo_V1_QuestionAnswer]) async throws
    /// Sends a plan back to the agent with what to change in it.
    func sendPlanBack(_ sessionID: String, requestID: String, feedback: String) async throws
    /// Changes what is given of the title, the model, the effort and the permission mode.
    func updateSession(
        _ sessionID: String, title: String?, model: String?, effort: String?, permissionMode: String?
    ) async throws
    /// Tries the connection of the machine machineID again now, rather than once its delay ends.
    func reconnectNow(machine machineID: String) async
}

extension SessionCommands {
    /// Sends the message alone, for commands that have no use for the settings.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], now: Bool, snapshot: SessionSnapshot?
    ) async throws {
        try await sendMessage(sessionID, text: text, images: images, now: now)
    }

    /// Sends the message without its identifier, for commands that give it none of their own.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], snapshot: SessionSnapshot?, clientMessageID: String?
    ) async throws {
        try await sendMessage(sessionID, text: text, images: images, now: false, snapshot: snapshot)
    }
}

extension Store: SessionCommands {
    /// Sends a message under the identifier the composer gave it.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], snapshot: SessionSnapshot?, clientMessageID: String?
    ) async throws {
        try await sendMessage(
            sessionID, text: text, images: images, now: false, snapshot: snapshot, clientMessageID: clientMessageID)
    }
}

/// Relaunch is what the app gives the chat for a message that relaunches a session imported from the
/// history: whether the session may take the settings of the user, asked as the message goes, the
/// settings it takes, and what records when the app relaunched it, so it comes on top of En cours at
/// that fixed time.
public struct Relaunch {
    /// allowed tells, as a message goes, whether it may carry the settings of the user, their secrets
    /// with them: a message it refuses goes without.
    public let allowed: @MainActor () -> Bool
    /// settings builds the snapshot of the settings of the user.
    public let settings: @MainActor () async throws -> SessionSnapshot
    /// relaunched records that the app relaunched the session of the given id.
    public let relaunched: @MainActor (String) -> Void

    /// Relaunch builds the settings with settings, when allowed says so as the message goes, and
    /// records a relaunch with relaunched.
    public init(
        allowed: @escaping @MainActor () -> Bool = { true },
        settings: @escaping @MainActor () async throws -> SessionSnapshot,
        relaunched: @escaping @MainActor (String) -> Void
    ) {
        self.allowed = allowed
        self.settings = settings
        self.relaunched = relaunched
    }
}
