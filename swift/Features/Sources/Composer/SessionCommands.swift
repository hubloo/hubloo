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
        _ sessionID: String, text: String, images: [MessageImage], now: Bool, snapshot: PreparedSnapshot?
    ) async throws
    // A message goes whole in one call, with what it answers, so one sent again goes as it went.
    // swiftlint:disable function_parameter_count
    /// Sends a message, with the snapshot of the settings a relaunch takes, under the identifier the
    /// composer gave it: sent again under the same one, as after a failure, the service takes it once.
    /// answersCardIDs are the cards the chat showed waiting as the user sent it, which the message
    /// answers instead when they still wait.
    func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], snapshot: PreparedSnapshot?,
        clientMessageID: String?, answersCardIDs: [String]
    ) async throws
    // swiftlint:enable function_parameter_count
    /// Takes a message of the user out of the queue of the agent, before the agent takes it, and
    /// returns whether it did: false when the agent took it first.
    func withdrawMessage(_ sessionID: String, clientMessageID: String) async throws -> Bool
    /// Takes the images of a message sent while the agent worked, as they were sent; none once the
    /// agent took it, or when it carried none.
    func takeImagesSent(_ sessionID: String, clientMessageID: String) -> [MessageImage]
    /// Has the agent take a message of the user waiting in its queue at once: the turn under way
    /// makes way for it, the messages waiting going with it in the order they were sent. Returns
    /// whether it still waited: false when the agent took it first.
    func sendNow(_ sessionID: String, clientMessageID: String) async throws -> Bool
    /// Stops what the agent does; the messages waiting in its queue come next. queued are those the
    /// composer shows waiting: a turn one of them opened since goes on, the user having stopped the
    /// turn before it.
    func interrupt(_ sessionID: String, queued: [String]) async throws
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
    /// Answers a card the agent waits on with what the user chose in it.
    func answerCard(sessionID: String, cardID: String, answer: Hubloo_V1_CardAnswer) async throws
    /// Declines a card the agent waits on, comment saying why, empty for no reason.
    func declineCard(sessionID: String, cardID: String, comment: String) async throws
    /// Runs an action of a card, a button the agent put on it.
    func actOnCard(sessionID: String, cardID: String, actionID: String) async throws
}

extension SessionCommands {
    /// Sends the message alone, for commands that have no use for the settings.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], now: Bool, snapshot: PreparedSnapshot?
    ) async throws {
        try await sendMessage(sessionID, text: text, images: images, now: now)
    }

    // The message goes whole in one call, as the requirement takes it.
    // swiftlint:disable function_parameter_count
    /// Sends the message without its identifier nor the cards it answers, for commands that give it
    /// none of their own.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], snapshot: PreparedSnapshot?,
        clientMessageID: String?, answersCardIDs: [String]
    ) async throws {
        try await sendMessage(sessionID, text: text, images: images, now: false, snapshot: snapshot)
    }
}

extension Store: SessionCommands {
    /// Sends a message under the identifier the composer gave it, answering the cards it names.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], snapshot: PreparedSnapshot?,
        clientMessageID: String?, answersCardIDs: [String]
    ) async throws {
        try await sendMessage(
            sessionID, text: text, images: images, now: false, snapshot: snapshot, clientMessageID: clientMessageID,
            answersCardIDs: answersCardIDs)
    }
    // swiftlint:enable function_parameter_count

    /// Answers a card of a session under a new command id.
    public func answerCard(sessionID: String, cardID: String, answer: Hubloo_V1_CardAnswer) async throws {
        try await answerCard(sessionID, cardID: cardID, answer: answer)
    }

    /// Declines a card of a session under a new command id.
    public func declineCard(sessionID: String, cardID: String, comment: String) async throws {
        try await declineCard(sessionID, cardID: cardID, comment: comment)
    }

    /// Runs an action of a card of a session under a new command id.
    public func actOnCard(sessionID: String, cardID: String, actionID: String) async throws {
        try await actOnCard(sessionID, cardID: cardID, actionID: actionID)
    }
}

/// Relaunch is what the app gives the chat for a message that relaunches a session imported from the
/// history: the settings the session takes, and what records when the app relaunched it, so it comes
/// on top of En cours at that fixed time.
public struct Relaunch {
    /// settings builds the settings of the user prepared for the machine of the given id, their
    /// secrets as that machine takes them (Store.prepare), the machine the store places the session
    /// on as the message goes.
    public let settings: @MainActor (String) async throws -> PreparedSnapshot
    /// relaunched records that the app relaunched the session of the given id.
    public let relaunched: @MainActor (String) -> Void

    /// Relaunch builds the settings with settings and records a relaunch with relaunched.
    public init(
        settings: @escaping @MainActor (String) async throws -> PreparedSnapshot,
        relaunched: @escaping @MainActor (String) -> Void
    ) {
        self.settings = settings
        self.relaunched = relaunched
    }
}
