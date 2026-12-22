import Foundation

/// The calls of the SessionService of a machine. Every command carries an identifier the app
/// generated, a message or a command id, so sending it again after a lost answer changes nothing.
extension ServiceClient {
    /// Starts a session in cwd with settings and its first message, identified by clientMessageID,
    /// with the images it carries; task makes it a chat of a task, whose agent may start without a
    /// message of the user: text and images are then empty.
    public func createSession(
        cwd: String, kind: String = "", settings: Hubloo_V1_SessionSettings, text: String,
        images: [MessageImage] = [], clientMessageID: String, task: SessionTask? = nil
    ) async throws -> Hubloo_V1_Session {
        var request = Hubloo_V1_CreateSessionRequest()
        request.cwd = cwd
        request.kind = kind
        request.settings = settings
        request.text = text
        request.images = images.map(\.attachment)
        request.clientMessageID = clientMessageID
        if let task {
            request.taskID = task.id
            request.taskRole = task.role
            request.taskStart = task.start
            request.language = task.language
        }
        let response: Hubloo_V1_CreateSessionResponse = try await call("POST", "/v1/sessions", body: request)
        return response.session
    }

    /// Returns a page of the sessions of the user, the most recently changed first, and the cursor
    /// the stream resumes after: the first page without pageToken, pageSize of them (0 for the
    /// default of the service).
    public func listSessions(
        includeArchived: Bool = false, pageSize: Int32 = 0, pageToken: String = ""
    ) async throws -> Hubloo_V1_ListSessionsResponse {
        var parameters: [String] = []
        if includeArchived { parameters.append("include_archived=true") }
        if pageSize > 0 { parameters.append("page_size=\(pageSize)") }
        if !pageToken.isEmpty { parameters.append("page_token=" + Self.escapeQueryValue(pageToken)) }
        return try await call(
            "GET", parameters.isEmpty ? "/v1/sessions" : "/v1/sessions?" + parameters.joined(separator: "&"))
    }

    /// Returns every session of the user, page after page, and the cursor of the first page: a
    /// session that changed while the next pages were read moved ahead of them, and the stream
    /// replays its change after that cursor.
    public func listAllSessions(includeArchived: Bool = false) async throws -> Hubloo_V1_ListSessionsResponse {
        var all = try await listSessions(includeArchived: includeArchived, pageSize: Self.sessionsPageSize)
        var token = all.nextPageToken
        var seen: Set<String> = []
        // A token seen before or an empty page would page forever: what was read is kept.
        while !token.isEmpty, seen.insert(token).inserted {
            let page = try await listSessions(
                includeArchived: includeArchived, pageSize: Self.sessionsPageSize, pageToken: token)
            guard !page.sessions.isEmpty else { break }
            all.sessions += page.sessions
            token = page.nextPageToken
        }
        all.nextPageToken = ""
        return all
    }

    /// The largest page of sessions the service answers.
    static let sessionsPageSize: Int32 = 500

    /// Returns the session sessionID.
    public func getSession(_ sessionID: String) async throws -> Hubloo_V1_Session {
        let response: Hubloo_V1_GetSessionResponse = try await call("GET", Self.sessionPath(sessionID))
        return response.session
    }

    /// Changes what is given of the title, the model, the effort and the permission mode of a session.
    public func updateSession(
        _ sessionID: String, title: String? = nil, model: String? = nil, effort: String? = nil,
        permissionMode: String? = nil, commandID: String
    ) async throws -> Hubloo_V1_Session {
        var request = Hubloo_V1_UpdateSessionRequest()
        request.sessionID = sessionID
        if let title { request.title = title }
        if let model { request.model = model }
        if let effort { request.effort = effort }
        if let permissionMode { request.permissionMode = permissionMode }
        request.commandID = commandID
        let response: Hubloo_V1_UpdateSessionResponse = try await call(
            "PATCH", Self.sessionPath(sessionID), body: request)
        return response.session
    }

    /// Gives the agent of a session a message identified by clientMessageID, with the images it
    /// carries; now interrupts the agent to give it right away. settings are the settings of the
    /// app, which a session imported from the history takes when the message relaunches it.
    /// answersCardIDs are the cards the chat showed waiting as the user sent it: the message answers
    /// those that still wait, in the words of the user, rather than going to the agent.
    public func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage] = [], clientMessageID: String, now: Bool = false,
        settings: Hubloo_V1_SessionSettings? = nil, answersCardIDs: [String] = []
    ) async throws {
        var request = Hubloo_V1_SendMessageRequest()
        request.sessionID = sessionID
        request.text = text
        request.images = images.map(\.attachment)
        request.clientMessageID = clientMessageID
        request.now = now
        request.answersCardIds = answersCardIDs
        if let settings { request.settings = settings }
        let _: Hubloo_V1_SendMessageResponse = try await call(
            "POST", Self.sessionPath(sessionID, "messages"), body: request)
    }

    /// Takes the message clientMessageID of a session out of the queue of its agent, before the
    /// agent takes it; returns whether it did, false when the agent took it first.
    public func withdrawMessage(_ sessionID: String, clientMessageID: String) async throws -> Bool {
        var request = Hubloo_V1_WithdrawMessageRequest()
        request.sessionID = sessionID
        request.clientMessageID = clientMessageID
        let response: Hubloo_V1_WithdrawMessageResponse = try await call(
            "POST", Self.sessionPath(sessionID, "messages", clientMessageID, "withdraw"), body: request)
        return response.withdrawn
    }

    /// Has the agent of a session take the message clientMessageID, waiting in its queue, at once:
    /// the turn under way makes way for it, the messages waiting going with it in the order they
    /// were sent. Returns whether it still waited, false when the agent took it first.
    public func sendMessageNow(_ sessionID: String, clientMessageID: String) async throws -> Bool {
        var request = Hubloo_V1_SendMessageNowRequest()
        request.sessionID = sessionID
        request.clientMessageID = clientMessageID
        let response: Hubloo_V1_SendMessageNowResponse = try await call(
            "POST", Self.sessionPath(sessionID, "messages", clientMessageID, "send-now"), body: request)
        return response.sent
    }

    /// Stops what the agent of a session does; the messages waiting in its queue come next. queued
    /// are those the app shows waiting: a turn one of them opened since goes on, the user having
    /// stopped the turn before it.
    public func interrupt(_ sessionID: String, queued: [String] = [], commandID: String) async throws {
        var request = Hubloo_V1_InterruptSessionRequest()
        request.sessionID = sessionID
        request.commandID = commandID
        request.queuedClientMessageIds = queued
        let _: Hubloo_V1_InterruptSessionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "interrupt"), body: request)
    }

    /// Answers the question requestID of the agent of a session: allow runs the tool, takes the
    /// answers to the questions or approves the plan; always allows the tool from now on; message
    /// says why it is refused; feedback, without allow, sends the plan back with what to change.
    public func answerPermission(
        _ sessionID: String, requestID: String, allow: Bool, always: Bool = false, message: String = "",
        answers: [Hubloo_V1_QuestionAnswer] = [], feedback: String = "", commandID: String
    ) async throws {
        var request = Hubloo_V1_AnswerPermissionRequest()
        request.sessionID = sessionID
        request.requestID = requestID
        request.allow = allow
        request.always = always
        request.message = message
        request.answers = answers
        request.feedback = feedback
        request.commandID = commandID
        let _: Hubloo_V1_AnswerPermissionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "permissions", requestID), body: request)
    }

    /// Answers the card cardID of a session the agent waits on with what the user chose in it.
    public func answerCard(
        _ sessionID: String, cardID: String, answer: Hubloo_V1_CardAnswer, commandID: String
    ) async throws {
        var request = Hubloo_V1_AnswerCardRequest()
        request.sessionID = sessionID
        request.cardID = cardID
        request.answer = answer
        request.commandID = commandID
        let _: Hubloo_V1_AnswerCardResponse = try await call(
            "POST", Self.sessionPath(sessionID, "cards", cardID, "answer"), body: request)
    }

    /// Declines the card cardID of a session the agent waits on, comment saying why, empty for no
    /// reason: the agent goes on without its answer.
    public func declineCard(_ sessionID: String, cardID: String, comment: String = "", commandID: String) async throws {
        var request = Hubloo_V1_AnswerCardRequest()
        request.sessionID = sessionID
        request.cardID = cardID
        request.decline = true
        request.answer.comment = comment
        request.commandID = commandID
        let _: Hubloo_V1_AnswerCardResponse = try await call(
            "POST", Self.sessionPath(sessionID, "cards", cardID, "answer"), body: request)
    }

    /// Runs the action actionID of the card cardID of a session, a button the agent put on it.
    public func actOnCard(_ sessionID: String, cardID: String, actionID: String, commandID: String) async throws {
        var request = Hubloo_V1_ActOnCardRequest()
        request.sessionID = sessionID
        request.cardID = cardID
        request.actionID = actionID
        request.commandID = commandID
        let _: Hubloo_V1_ActOnCardResponse = try await call(
            "POST", Self.sessionPath(sessionID, "cards", cardID, "actions", actionID), body: request)
    }

    /// Returns the bytes of the asset assetID of a card of a session, as the service copied them when
    /// the card was shown, and their media type; throws the error the API answered. The bytes come
    /// raw; only an error comes in protobuf, which the request asks for so its code reads.
    public func asset(_ sessionID: String, assetID: String) async throws -> (data: Data, mediaType: String) {
        let response = try await transport.send(
            HTTPRequest(
                method: "GET", path: Self.sessionPath(sessionID, "assets", assetID),
                headers: ["Accept": Self.protobuf]))
        guard (200..<300).contains(response.status) else { throw APIError(response) }
        return (response.body, response.headers["content-type"] ?? "")
    }

    /// Records that the user has seen a session up to now.
    public func markRead(_ sessionID: String, commandID: String) async throws {
        var request = Hubloo_V1_MarkReadRequest()
        request.sessionID = sessionID
        request.commandID = commandID
        let _: Hubloo_V1_MarkReadResponse = try await call("POST", Self.sessionPath(sessionID, "read"), body: request)
    }

    /// Archives a session.
    public func archive(_ sessionID: String, commandID: String) async throws {
        var request = Hubloo_V1_ArchiveSessionRequest()
        request.sessionID = sessionID
        request.commandID = commandID
        let _: Hubloo_V1_ArchiveSessionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "archive"), body: request)
    }

    /// Brings an archived session back to the views.
    public func unarchive(_ sessionID: String, commandID: String) async throws {
        var request = Hubloo_V1_UnarchiveSessionRequest()
        request.sessionID = sessionID
        request.commandID = commandID
        let _: Hubloo_V1_UnarchiveSessionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "unarchive"), body: request)
    }

    /// Ends the agent of a session; its next message starts it again where it stopped.
    public func stop(_ sessionID: String, commandID: String) async throws {
        var request = Hubloo_V1_StopSessionRequest()
        request.sessionID = sessionID
        request.commandID = commandID
        let _: Hubloo_V1_StopSessionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "stop"), body: request)
    }

    /// Marks a session as done by hand; a new message reopens it.
    public func complete(_ sessionID: String, commandID: String) async throws -> Hubloo_V1_Session {
        var request = Hubloo_V1_CompleteSessionRequest()
        request.sessionID = sessionID
        request.commandID = commandID
        let response: Hubloo_V1_CompleteSessionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "complete"), body: request)
        return response.session
    }

    /// Starts a new session in the folder and with the settings of a session, with an empty
    /// conversation, and returns it.
    public func duplicate(_ sessionID: String, commandID: String) async throws -> Hubloo_V1_Session {
        var request = Hubloo_V1_DuplicateSessionRequest()
        request.sessionID = sessionID
        request.commandID = commandID
        let response: Hubloo_V1_DuplicateSessionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "duplicate"), body: request)
        return response.session
    }

    /// Deletes a session for good, with its conversation.
    public func deleteSession(_ sessionID: String, commandID: String) async throws {
        var request = Hubloo_V1_DeleteSessionRequest()
        request.sessionID = sessionID
        request.commandID = commandID
        let _: Hubloo_V1_DeleteSessionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "delete"), body: request)
    }

    /// Takes a session back to just before the message of the user clientMessageID, restoring what
    /// mode says.
    public func rewind(
        _ sessionID: String, toMessage clientMessageID: String, mode: Hubloo_V1_RewindMode, commandID: String
    ) async throws -> Hubloo_V1_RewindSessionResponse {
        var request = Hubloo_V1_RewindSessionRequest()
        request.sessionID = sessionID
        request.clientMessageID = clientMessageID
        request.mode = mode
        request.commandID = commandID
        return try await call("POST", Self.sessionPath(sessionID, "rewind"), body: request)
    }

    /// Starts a new session with the conversation of a session before the message of the user
    /// clientMessageID, and returns it.
    public func fork(_ sessionID: String, fromMessage clientMessageID: String, commandID: String) async throws
        -> Hubloo_V1_Session
    {
        var request = Hubloo_V1_ForkSessionRequest()
        request.sessionID = sessionID
        request.clientMessageID = clientMessageID
        request.commandID = commandID
        let response: Hubloo_V1_ForkSessionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "fork"), body: request)
        return response.session
    }

    /// Tells the service whether the app shows a session, which quickens the refresh of its pull
    /// request while its checks run.
    public func viewSession(_ sessionID: String, viewed: Bool) async throws {
        var request = Hubloo_V1_ViewSessionRequest()
        request.sessionID = sessionID
        request.viewed = viewed
        let _: Hubloo_V1_ViewSessionResponse = try await call(
            "POST", Self.sessionPath(sessionID, "view"), body: request)
    }

    /// Returns a page of the items of a session, oldest first, ending before the position before (0
    /// for the most recent page), of limit items (0 for the default of the service), of the agents
    /// of scope.
    public func listItems(_ sessionID: String, before: Int64 = 0, limit: Int32 = 0, scope: ItemScope = .all)
        async throws -> Hubloo_V1_ListItemsResponse
    {
        var query: [String] = []
        if before > 0 { query.append("before=\(before)") }
        if limit > 0 { query.append("limit=\(limit)") }
        switch scope {
        case .all:
            break
        case .main:
            query.append("agent_scope=AGENT_SCOPE_MAIN")
        case .agent(let agentID):
            query.append("agent_scope=AGENT_SCOPE_AGENT&agent_id=\(Self.escapeQueryValue(agentID))")
        }
        let path = Self.sessionPath(sessionID, "items") + (query.isEmpty ? "" : "?" + query.joined(separator: "&"))
        return try await call("GET", path)
    }

    /// The path of a session, then of segments under it, each escaped.
    static func sessionPath(_ sessionID: String, _ segments: String...) -> String {
        (["v1", "sessions", sessionID] + segments).reduce("") { path, segment in
            path + "/" + (segment.addingPercentEncoding(withAllowedCharacters: .urlPathSegmentAllowed) ?? segment)
        }
    }
}

extension CharacterSet {
    /// The characters a path segment keeps as they are: the path allowed ones but the slash.
    fileprivate static let urlPathSegmentAllowed = CharacterSet.urlPathAllowed.subtracting(
        CharacterSet(charactersIn: "/"))
}
