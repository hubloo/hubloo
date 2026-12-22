import Foundation

/// The commands of the UI, each sent to the machine of its session. None changes the state of the
/// store, but a message pending until the service reflects it.
///
/// Each action of the user gets one identifier, sent with every attempt: when an answer is lost, the
/// command is sent again under the same identifier, and the service runs it only once.
extension Store {
    /// How many times a command is sent before its error is thrown.
    nonisolated static let commandAttempts = 3
    /// The wait before the second attempt, doubled before each next one.
    nonisolated static let commandRetryDelay: Duration = .milliseconds(250)

    /// Starts a session on the machine machineID with settings as they go on the wire and returns its
    /// id; the session appears once its event arrives. A retry after a lost answer passes the
    /// clientMessageID of the first attempt, so the service starts the session once; nil gives the
    /// message a new one. task makes the session a chat of a task of that machine.
    func createSession(
        on machineID: String, cwd: String, kind: String = "", settings: Hubloo_V1_SessionSettings, text: String,
        images: [MessageImage] = [], clientMessageID: String? = nil, task: SessionTask? = nil
    ) async throws -> String {
        guard let machine = machines[machineID] else { throw StoreError.unknownMachine(machineID) }
        let session = try await retrying(clientMessageID ?? makeID()) { id in
            try await machine.client.createSession(
                cwd: cwd, kind: kind, settings: settings, text: text, images: images, clientMessageID: id, task: task)
        }
        return session.id
    }

    /// Starts a session on the machine machineID with the settings of the user prepared for it
    /// (prepare), the one form of the settings the interface sends, and returns its id;
    /// clientMessageID and task are as above. A snapshot prepared for another machine throws
    /// StoreError.preparedForAnotherMachine, and nothing goes.
    public func createSession(
        on machineID: String, cwd: String, kind: String = "", snapshot: PreparedSnapshot, text: String,
        images: [MessageImage] = [], clientMessageID: String? = nil, task: SessionTask? = nil
    ) async throws -> String {
        guard snapshot.machineID == machineID else { throw StoreError.preparedForAnotherMachine(machineID) }
        return try await createSession(
            on: machineID, cwd: cwd, kind: kind, settings: snapshot.message, text: text, images: images,
            clientMessageID: clientMessageID, task: task)
    }

    /// Changes what is given of the title, the model, the effort and the permission mode of a session.
    public func updateSession(
        _ sessionID: String, title: String? = nil, model: String? = nil, effort: String? = nil,
        permissionMode: String? = nil
    ) async throws {
        _ = try await command(sessionID) { client, id in
            try await client.updateSession(
                sessionID, title: title, model: model, effort: effort, permissionMode: permissionMode, commandID: id)
        }
    }

    /// Sends a message to the agent of a session, with the images it carries; it shows as pending
    /// until the service reflects it.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage] = [], now: Bool = false
    ) async throws {
        try await sendMessage(sessionID, text: text, images: images, now: now, snapshot: nil)
    }

    /// Sends a message to the agent of a session with the settings of the user prepared for its
    /// machine (prepare), which a session imported from the history, which has none, takes when the
    /// message relaunches it. A refusal because another process still writes the session marks it
    /// live.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage] = [], now: Bool, snapshot: PreparedSnapshot?
    ) async throws {
        try await sendMessage(sessionID, text: text, images: images, now: now, snapshot: snapshot, clientMessageID: nil)
    }

    /// Sends a message as sendMessage(_:text:images:now:snapshot:) does, under clientMessageID when
    /// given: a message sent again under the identifier it went under, which the service takes once.
    /// A message the conversation holds already is sent: sent again after its send failed, it goes
    /// nowhere, and a failure answered once it came is no failure. A service that answers an error
    /// after it kept the message, before its item comes, has it given back; sent again, it goes
    /// nowhere. A snapshot prepared for another machine than the one of the session throws
    /// StoreError.preparedForAnotherMachine, and nothing goes. answersCardIDs are the cards the
    /// chat showed waiting as the user sent the message, which it answers instead when they still
    /// wait.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage] = [], now: Bool, snapshot: PreparedSnapshot?,
        clientMessageID: String?, answersCardIDs: [String] = []
    ) async throws {
        let client = try client(for: sessionID)
        if let snapshot, let machineID = machineOfSession[sessionID], snapshot.machineID != machineID {
            throw StoreError.preparedForAnotherMachine(machineID)
        }
        let message = PendingMessage(
            clientMessageID: clientMessageID ?? makeID(), sessionID: sessionID, text: text, images: images)
        let id = message.clientMessageID
        // Only a message whose send failed is looked for: one sent for the first time is not there.
        if unsentMessages[sessionID]?.contains(id) == true, holdsMessage(id, of: sessionID) {
            unsent(id, of: sessionID, false)
            return
        }
        pending[sessionID, default: []].append(message)
        imagesSent.keep(images, of: id)
        do {
            try await retrying(id) { id in
                try await client.sendMessage(
                    sessionID, text: text, images: images, clientMessageID: id, now: now, settings: snapshot?.message,
                    answersCardIDs: answersCardIDs)
            }
            unsent(id, of: sessionID, false)
        } catch {
            removePending(id, in: sessionID)
            _ = imagesSent.take(id)
            if holdsMessage(id, of: sessionID) {
                unsent(id, of: sessionID, false)
                return
            }
            unsent(id, of: sessionID, true)
            noteRefusal(error, of: sessionID)
            throw error
        }
    }

    /// Records that the send of a message of a session failed, or no longer counts as failed.
    private func unsent(_ clientMessageID: String, of sessionID: String, _ failed: Bool) {
        if failed {
            unsentMessages[sessionID, default: []].insert(clientMessageID)
        } else if unsentMessages[sessionID]?.remove(clientMessageID) != nil, unsentMessages[sessionID]?.isEmpty == true
        {
            unsentMessages[sessionID] = nil
        }
    }

    /// Whether the conversation of a session holds the message of the user clientMessageID, read from
    /// its end, where a message just sent stands: a failed send alone reads it, which allocates nothing.
    func holdsMessage(_ clientMessageID: String, of sessionID: String) -> Bool {
        let items = items(for: sessionID, scope: .main) ?? items(for: sessionID) ?? []
        return items.lastIndex { item in
            if case .userMessage(let message) = item.content {
                message.clientMessageID == clientMessageID
            } else {
                false
            }
        } != nil
    }

    /// Takes the images of a message sent while the agent worked, as they were sent, to edit it
    /// again; none once its agent took it, or when it carried none.
    public func takeImagesSent(_ sessionID: String, clientMessageID: String) -> [MessageImage] {
        imagesSent.take(clientMessageID)
    }

    /// Takes a message of the user out of the queue of the agent of a session, before the agent
    /// takes it, and returns whether it did: false when the agent took it first. Its item is
    /// withdrawn by its event.
    public func withdrawMessage(_ sessionID: String, clientMessageID: String) async throws -> Bool {
        try await command(sessionID) { client, _ in
            try await client.withdrawMessage(sessionID, clientMessageID: clientMessageID)
        }
    }

    /// Has the agent of a session take a message of the user waiting in its queue at once: the turn
    /// under way makes way for it, the messages waiting going with it in the order they were sent.
    /// Returns whether it still waited, false when the agent took it first.
    public func sendNow(_ sessionID: String, clientMessageID: String) async throws -> Bool {
        try await command(sessionID) { client, _ in
            try await client.sendMessageNow(sessionID, clientMessageID: clientMessageID)
        }
    }

    /// Stops what the agent of a session does; the messages waiting in its queue come next. queued
    /// are those the app shows waiting: a turn one of them opened since goes on, the user having
    /// stopped the turn before it.
    public func interrupt(_ sessionID: String, queued: [String] = []) async throws {
        try await command(sessionID) { client, id in
            try await client.interrupt(sessionID, queued: queued, commandID: id)
        }
    }

    /// Answers the question requestID of the agent of a session: allow runs the tool or approves the
    /// plan; always allows the tool from now on; message says why it is refused.
    public func answerPermission(
        _ sessionID: String, requestID: String, allow: Bool, always: Bool = false, message: String = ""
    ) async throws {
        try await command(sessionID) { client, id in
            try await client.answerPermission(
                sessionID, requestID: requestID, allow: allow, always: always, message: message, commandID: id)
        }
    }

    /// Answers the questions requestID of the agent of a session, with one answer per question.
    public func answerQuestions(
        _ sessionID: String, requestID: String, answers: [Hubloo_V1_QuestionAnswer]
    ) async throws {
        try await command(sessionID) { client, id in
            try await client.answerPermission(
                sessionID, requestID: requestID, allow: true, answers: answers, commandID: id)
        }
    }

    /// Sends the plan requestID of the agent of a session back with feedback, what to change: the
    /// agent reworks it.
    public func sendPlanBack(_ sessionID: String, requestID: String, feedback: String) async throws {
        try await command(sessionID) { client, id in
            try await client.answerPermission(
                sessionID, requestID: requestID, allow: false, feedback: feedback, commandID: id)
        }
    }

    /// Answers a card of a session the agent waits on with what the user chose in it; the card
    /// changes once its event arrives.
    public func answerCard(_ sessionID: String, cardID: String, answer: Hubloo_V1_CardAnswer) async throws {
        try await command(sessionID) { client, id in
            try await client.answerCard(sessionID, cardID: cardID, answer: answer, commandID: id)
        }
    }

    /// Declines a card of a session the agent waits on, comment saying why, empty for no reason.
    public func declineCard(_ sessionID: String, cardID: String, comment: String = "") async throws {
        try await command(sessionID) { client, id in
            try await client.declineCard(sessionID, cardID: cardID, comment: comment, commandID: id)
        }
    }

    /// Runs an action of a card of a session, a button the agent put on it.
    public func actOnCard(_ sessionID: String, cardID: String, actionID: String) async throws {
        try await command(sessionID) { client, id in
            try await client.actOnCard(sessionID, cardID: cardID, actionID: actionID, commandID: id)
        }
    }

    /// Records that the user has seen a session.
    public func markRead(_ sessionID: String) async throws {
        try await command(sessionID) { client, id in try await client.markRead(sessionID, commandID: id) }
    }

    /// Archives a session.
    public func archive(_ sessionID: String) async throws {
        try await command(sessionID) { client, id in try await client.archive(sessionID, commandID: id) }
    }

    /// Brings an archived session back to the views.
    public func unarchive(_ sessionID: String) async throws {
        try await command(sessionID) { client, id in try await client.unarchive(sessionID, commandID: id) }
    }

    /// Ends the agent of a session; its next message starts it again where it stopped.
    public func stop(_ sessionID: String) async throws {
        try await command(sessionID) { client, id in try await client.stop(sessionID, commandID: id) }
    }

    /// Marks a session as done; a new message reopens it.
    public func complete(_ sessionID: String) async throws {
        _ = try await command(sessionID) { client, id in try await client.complete(sessionID, commandID: id) }
    }

    /// Starts a new session in the folder and with the settings of a session, with an empty
    /// conversation, and returns its id; it appears once its event arrives.
    public func duplicate(_ sessionID: String) async throws -> String {
        try await command(sessionID) { client, id in try await client.duplicate(sessionID, commandID: id) }.id
    }

    /// Deletes a session for good; it leaves the store once its event arrives.
    public func delete(_ sessionID: String) async throws {
        try await command(sessionID) { client, id in try await client.deleteSession(sessionID, commandID: id) }
    }

    /// Takes a session back to just before the message of the user clientMessageID, restoring what
    /// mode says; the items it drops are withdrawn by their events. It returns the messages of the
    /// user that waited in the queue of the agent and left with the conversation, which the agent
    /// never gets.
    @discardableResult
    public func rewind(_ sessionID: String, toMessage clientMessageID: String, mode: Hubloo_V1_RewindMode)
        async throws -> [Hubloo_V1_UserMessage]
    {
        try await command(sessionID) { client, id in
            try await client.rewind(sessionID, toMessage: clientMessageID, mode: mode, commandID: id)
        }.dropped
    }

    /// Starts a new session with the conversation of a session before the message of the user
    /// clientMessageID, and returns its id.
    public func fork(_ sessionID: String, fromMessage clientMessageID: String) async throws -> String {
        try await command(sessionID) { client, id in
            try await client.fork(sessionID, fromMessage: clientMessageID, commandID: id)
        }.id
    }

    /// Tells the machine of a session that the app shows it, or no longer does: the UI calls it when
    /// the session appears and when it leaves the screen.
    public func viewSession(_ sessionID: String, viewed: Bool) async throws {
        try await client(for: sessionID).viewSession(sessionID, viewed: viewed)
    }

    func client(for sessionID: String) throws -> ServiceClient {
        guard let machineID = machineOfSession[sessionID] else { throw StoreError.unknownSession(sessionID) }
        guard let machine = machines[machineID] else { throw StoreError.unknownMachine(machineID) }
        return machine.client
    }

    /// Sends a command of the user to the machine of a session under a new command id.
    @discardableResult
    func command<Answer>(
        _ sessionID: String, _ send: (ServiceClient, String) async throws -> Answer
    ) async throws -> Answer {
        let client = try client(for: sessionID)
        return try await retrying(makeID()) { id in try await send(client, id) }
    }

    /// Sends a command under id until an answer comes back (retrying(_:sleep:_:)).
    func retrying<Answer>(_ id: String, _ send: (String) async throws -> Answer) async throws -> Answer {
        try await Kit.retrying(id, sleep: sleep, send)
    }

    /// Drops the pending message an item of the user reflects.
    func reconcile(_ item: Hubloo_V1_Item) {
        guard case .userMessage(let message) = item.content, !message.clientMessageID.isEmpty else { return }
        removePending(message.clientMessageID, in: item.sessionID)
        // Its agent took it: nobody edits it any more.
        if !message.queued { _ = imagesSent.take(message.clientMessageID) }
    }

    func removePending(_ clientMessageID: String, in sessionID: String) {
        guard let index = pending[sessionID]?.firstIndex(where: { $0.clientMessageID == clientMessageID }) else {
            return
        }
        pending[sessionID]?.remove(at: index)
        if pending[sessionID]?.isEmpty == true { pending[sessionID] = nil }
    }
}

/// Sends a command under id until an answer comes back: an error the service answered, or a
/// cancellation, is thrown at once; a lost answer sends the command again, with the same id, after a
/// wait of sleep.
func retrying<Answer>(
    isolation: isolated (any Actor)? = #isolation, _ id: String, sleep: MachineConnection.Sleep,
    _ send: (String) async throws -> Answer
) async throws -> Answer {
    var delay = Store.commandRetryDelay
    for _ in 1..<Store.commandAttempts {
        do {
            return try await send(id)
        } catch let error where !(error is APIError || error is CancellationError) {
            try await sleep(delay)
            delay *= 2
        }
    }
    return try await send(id)
}
