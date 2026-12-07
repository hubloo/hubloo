import Composer
import FeatureCore

@testable import Kit

/// RecordingCommands records the commands a screen sends, in order, and fails them when told.
@MainActor
final class RecordingCommands: SessionCommands {
    enum Command: Equatable {
        case send(String, now: Bool)
        case withdraw(String)
        case sendNow(String)
        case interrupt(queued: [String])
        case answer(requestID: String, allow: Bool, always: Bool)
        case answerQuestions(requestID: String, answers: [Hubloo_V1_QuestionAnswer])
        case planBack(requestID: String, feedback: String)
        case update(title: String?, model: String?, effort: String?, mode: String?)
        case reconnect(machine: String)
        case answerCard(cardID: String, answer: Hubloo_V1_CardAnswer)
        case declineCard(cardID: String, comment: String)
        case actOnCard(cardID: String, actionID: String)
    }

    struct Failure: Error {}

    private(set) var commands: [Command] = []
    /// The images of each message sent, in order.
    private(set) var sentImages: [[MessageImage]] = []
    /// Whether each message sent carried the settings of the app, in order.
    private(set) var carriedSettings: [Bool] = []
    /// The identifier each message went under, in order, those that failed included.
    private(set) var clientMessageIDs: [String?] = []
    /// The cards each message answers, in order, those that failed included.
    private(set) var answeredCards: [[String]] = []
    var failsSending = false
    /// Whether the service refuses the images of a message.
    var refusesImages = false
    /// Whether the service refuses what to change in a plan.
    var failsPlanBack = false
    /// Whether the service refuses the answers to questions, as while the agent restarts.
    var failsAnswering = false
    /// Whether the service cannot be reached to take a message back.
    var failsWithdrawing = false
    /// Whether the service predates the command that sends a waiting message now.
    var lacksSendNow = false
    /// Whether the service cannot be reached to send a waiting message now.
    var failsSendingNow = false
    /// The messages, by their identifier, the agent took before they could be taken back.
    var taken: Set<String> = []
    /// The images of the messages sent while the agent worked, by their identifier, as the Store
    /// keeps them until the agent takes them.
    var imagesSent: [String: [MessageImage]] = [:]
    /// What happens while a message is on its way, before the service answers.
    var whileSending: (@MainActor () -> Void)?

    func sendMessage(_ sessionID: String, text: String, images: [MessageImage], now: Bool) async throws {
        whileSending?()
        if failsSending { throw Failure() }
        if refusesImages, !images.isEmpty {
            throw APIError(status: 400, code: MessageImage.refusedCode, message: "image 1 cannot be decoded")
        }
        commands.append(.send(text, now: now))
        sentImages.append(images)
    }

    func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], now: Bool, snapshot: PreparedSnapshot?
    ) async throws {
        try await sendMessage(sessionID, text: text, images: images, now: now)
        carriedSettings.append(snapshot != nil)
    }

    // swiftlint:disable:next function_parameter_count
    func sendMessage(
        _ sessionID: String, text: String, images: [MessageImage], snapshot: PreparedSnapshot?,
        clientMessageID: String?, answersCardIDs: [String]
    ) async throws {
        clientMessageIDs.append(clientMessageID)
        answeredCards.append(answersCardIDs)
        try await sendMessage(sessionID, text: text, images: images, now: false, snapshot: snapshot)
    }

    func withdrawMessage(_ sessionID: String, clientMessageID: String) async throws -> Bool {
        if failsWithdrawing { throw Failure() }
        commands.append(.withdraw(clientMessageID))
        return !taken.contains(clientMessageID)
    }

    func takeImagesSent(_ sessionID: String, clientMessageID: String) -> [MessageImage] {
        imagesSent.removeValue(forKey: clientMessageID) ?? []
    }

    func sendNow(_ sessionID: String, clientMessageID: String) async throws -> Bool {
        if failsSendingNow { throw Failure() }
        if lacksSendNow { throw APIError(status: 404, code: "NOT_FOUND", message: "no route") }
        commands.append(.sendNow(clientMessageID))
        return !taken.contains(clientMessageID)
    }

    func interrupt(_ sessionID: String, queued: [String]) async throws {
        commands.append(.interrupt(queued: queued))
    }

    func answerPermission(_ sessionID: String, requestID: String, allow: Bool, always: Bool, message: String)
        async throws
    {
        commands.append(.answer(requestID: requestID, allow: allow, always: always))
    }

    func answerQuestions(_ sessionID: String, requestID: String, answers: [Hubloo_V1_QuestionAnswer]) async throws {
        if failsAnswering { throw Failure() }
        commands.append(.answerQuestions(requestID: requestID, answers: answers))
    }

    func sendPlanBack(_ sessionID: String, requestID: String, feedback: String) async throws {
        if failsPlanBack { throw Failure() }
        commands.append(.planBack(requestID: requestID, feedback: feedback))
    }

    func updateSession(
        _ sessionID: String, title: String?, model: String?, effort: String?, permissionMode: String?
    ) async throws {
        commands.append(.update(title: title, model: model, effort: effort, mode: permissionMode))
    }

    func reconnectNow(machine machineID: String) async {
        commands.append(.reconnect(machine: machineID))
    }

    func answerCard(sessionID: String, cardID: String, answer: Hubloo_V1_CardAnswer) async throws {
        commands.append(.answerCard(cardID: cardID, answer: answer))
    }

    func declineCard(sessionID: String, cardID: String, comment: String) async throws {
        commands.append(.declineCard(cardID: cardID, comment: comment))
    }

    func actOnCard(sessionID: String, cardID: String, actionID: String) async throws {
        commands.append(.actOnCard(cardID: cardID, actionID: actionID))
    }
}

/// Sessions builds the sessions and stores of the tests.
@MainActor
enum Sessions {
    static let id = "ses_1"

    static func session(
        state: Hubloo_V1_SessionState = .waiting, mode: String = "auto",
        permission: (tool: String, input: String)? = nil
    ) -> Hubloo_V1_Session {
        var session = PreviewFixtures.session(id, "Auth en middleware", cwd: "/repo", state: state)
        session.settings.permissionMode = mode
        session.settings.model = "claude-opus-5-5"
        if let permission {
            var request = Hubloo_V1_PermissionRequest()
            request.requestID = "req_1"
            request.toolName = permission.tool
            request.inputJson = permission.input
            session.pendingPermissions = [request]
        }
        return session
    }

    static func store(_ session: Hubloo_V1_Session, items: [Hubloo_V1_Item] = []) -> Store {
        Store(
            snapshot: StoreSnapshot(machines: [
                PreviewFixtures.machineID: .init(sessions: [session], items: [id: items])
            ]))
    }

    static func toolCall(_ name: String, input: String = "{}", filePath: String = "", position: Int64 = 1)
        -> Hubloo_V1_Item
    {
        var item = Hubloo_V1_Item()
        item.id = "itm_\(position)"
        item.sessionID = id
        item.position = position
        var call = Hubloo_V1_ToolCall()
        call.name = name
        call.inputJson = input
        call.filePath = filePath
        item.content = .toolCall(call)
        return item
    }
}

/// ListedModels is a catalog of the given models, known at once.
@MainActor
final class ListedModels: ModelCatalog {
    let listed: [ModelChoice]
    /// The effort the agent of the session runs with, as the machine tells it.
    var running: String?
    /// How many times the models were asked again however recent.
    private(set) var reloads = 0

    init(_ ids: [String], running: String? = nil) {
        listed = ids.enumerated().map { index, id in
            let model = ModelNaming.choice(for: id)
            return ModelChoice(
                id: id, provider: model.provider, family: model.family, version: model.version, order: index)
        }
        self.running = running
    }

    func models(for sessionID: String) async -> [ModelChoice] { listed }

    func reloadModels(for sessionID: String) async -> [ModelChoice] {
        reloads += 1
        return listed
    }

    func keptModels(for sessionID: String) -> [ModelChoice]? { listed }

    func keptRunningEffort(for sessionID: String) -> String? { running }
}
