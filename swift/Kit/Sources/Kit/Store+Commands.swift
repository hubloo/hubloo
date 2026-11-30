import Foundation

/// The commands of the UI, each sent to the machine of its session. None changes the state of the
/// store, but a message pending until the service reflects it.
extension Store {
    /// Starts a session on the machine machineID and returns its id; the session appears once its
    /// event arrives. A retry after a lost answer passes the clientMessageID of the first attempt, so
    /// the service starts the session once; nil gives the message a new one.
    public func createSession(
        on machineID: String, cwd: String, kind: String = "", settings: Hubloo_V1_SessionSettings, text: String,
        clientMessageID: String? = nil
    ) async throws -> String {
        guard let machine = machines[machineID] else { throw StoreError.unknownMachine(machineID) }
        let session = try await machine.client.createSession(
            cwd: cwd, kind: kind, settings: settings, text: text, clientMessageID: clientMessageID ?? makeID())
        return session.id
    }

    /// Starts a session on the machine machineID with the snapshot of the settings of the user, the
    /// one form of the settings the interface holds, and returns its id; clientMessageID is as above.
    public func createSession(
        on machineID: String, cwd: String, kind: String = "", snapshot: SessionSnapshot, text: String,
        clientMessageID: String? = nil
    ) async throws -> String {
        try await createSession(
            on: machineID, cwd: cwd, kind: kind, settings: snapshot.message, text: text,
            clientMessageID: clientMessageID)
    }

    /// Changes what is given of the title, the model, the effort and the permission mode of a session.
    public func updateSession(
        _ sessionID: String, title: String? = nil, model: String? = nil, effort: String? = nil,
        permissionMode: String? = nil
    ) async throws {
        _ = try await client(for: sessionID).updateSession(
            sessionID, title: title, model: model, effort: effort, permissionMode: permissionMode)
    }

    /// Sends a message to the agent of a session; it shows as pending until the service reflects it.
    public func sendMessage(_ sessionID: String, text: String, now: Bool = false) async throws {
        let client = try client(for: sessionID)
        let message = PendingMessage(clientMessageID: makeID(), sessionID: sessionID, text: text)
        pending[sessionID, default: []].append(message)
        do {
            try await client.sendMessage(sessionID, text: text, clientMessageID: message.clientMessageID, now: now)
        } catch {
            removePending(message.clientMessageID, in: sessionID)
            throw error
        }
    }

    /// Stops what the agent of a session does.
    public func interrupt(_ sessionID: String) async throws {
        try await client(for: sessionID).interrupt(sessionID)
    }

    /// Answers the question requestID of the agent of a session: allow runs the tool or approves the
    /// plan; always allows the tool from now on; message says why it is refused.
    public func answerPermission(
        _ sessionID: String, requestID: String, allow: Bool, always: Bool = false, message: String = ""
    ) async throws {
        try await client(for: sessionID).answerPermission(
            sessionID, requestID: requestID, allow: allow, always: always, message: message)
    }

    /// Answers the questions requestID of the agent of a session, with one answer per question.
    public func answerQuestions(
        _ sessionID: String, requestID: String, answers: [Hubloo_V1_QuestionAnswer]
    ) async throws {
        try await client(for: sessionID).answerPermission(
            sessionID, requestID: requestID, allow: true, answers: answers)
    }

    /// Sends the plan requestID of the agent of a session back with feedback, what to change: the
    /// agent reworks it.
    public func sendPlanBack(_ sessionID: String, requestID: String, feedback: String) async throws {
        try await client(for: sessionID).answerPermission(
            sessionID, requestID: requestID, allow: false, feedback: feedback)
    }

    /// Records that the user has seen a session.
    public func markRead(_ sessionID: String) async throws {
        try await client(for: sessionID).markRead(sessionID)
    }

    /// Archives a session.
    public func archive(_ sessionID: String) async throws {
        try await client(for: sessionID).archive(sessionID)
    }

    func client(for sessionID: String) throws -> ServiceClient {
        guard let machineID = machineOfSession[sessionID] else { throw StoreError.unknownSession(sessionID) }
        guard let machine = machines[machineID] else { throw StoreError.unknownMachine(machineID) }
        return machine.client
    }
}
