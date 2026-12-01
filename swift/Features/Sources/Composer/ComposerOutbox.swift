import Foundation
import Kit
import Observation
import os

/// QueuedMessage is a message written while the agent works, held by the app until the turn ends.
public struct QueuedMessage: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    /// The images it carries.
    public let images: [MessageImage]
    /// Whether the service refused it for good: the flushes pass over it, and it waits for the user
    /// to send it again or cancel it.
    public var isRefused: Bool

    public init(id: UUID = UUID(), text: String, images: [MessageImage] = [], isRefused: Bool = false) {
        self.id = id
        self.text = text
        self.images = images
        self.isRefused = isRefused
    }

    /// The message refused for good.
    var refused: QueuedMessage {
        QueuedMessage(id: id, text: text, images: images, isRefused: true)
    }
}

/// ComposerOutbox holds the messages written while the agent of a session works. They show in the
/// conversation, faded, until the turn ends and they are sent in order; until then each can be sent
/// right away, interrupting the agent, or cancelled. The app holds them rather than the service so
/// that a cancelled message never reaches the agent.
@MainActor @Observable
public final class ComposerOutbox {
    private var queues: [String: [QueuedMessage]] = [:]
    @ObservationIgnored private var watchers: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored private let logger = Logger(subsystem: "com.hubloo.app", category: "composer")

    /// The wait before the first retry of a refused flush; it doubles at each retry, up to the last.
    static let firstRetry: Duration = .seconds(1)
    static let lastRetry: Duration = .seconds(30)

    /// An outbox that waits between its retries with sleep, which the tests replace.
    public init(sleep: @escaping @Sendable (Duration) async throws -> Void = SystemClock.sleep) {
        self.sleep = sleep
    }

    /// Whether a refused flush of the session sessionID waits to be tried again.
    public func isRetrying(_ sessionID: String) -> Bool {
        retries[sessionID] != nil
    }

    /// retryEnded returns once the retries of the session sessionID under way end, at once when none
    /// is.
    func retryEnded(_ sessionID: String) async {
        await retries[sessionID]?.value
    }

    /// Whether the outbox follows the session sessionID in a Store, waiting for its turn to end.
    func isWatching(_ sessionID: String) -> Bool {
        watchers[sessionID] != nil
    }

    /// The messages waiting in the session sessionID, in the order they were written.
    public func messages(in sessionID: String) -> [QueuedMessage] {
        queues[sessionID] ?? []
    }

    /// Queues a message and the images it carries in the session sessionID.
    public func enqueue(_ text: String, images: [MessageImage] = [], in sessionID: String) {
        queues[sessionID, default: []].append(QueuedMessage(text: text, images: images))
    }

    /// Drops a waiting message.
    public func cancel(_ messageID: UUID, in sessionID: String) {
        queues[sessionID]?.removeAll { $0.id == messageID }
        if queues[sessionID]?.isEmpty == true { queues[sessionID] = nil }
    }

    /// Sends a waiting message now: the agent stops to read it.
    public func sendNow(_ messageID: UUID, in sessionID: String, through commands: any SessionCommands) async {
        guard let message = messages(in: sessionID).first(where: { $0.id == messageID }) else { return }
        cancel(messageID, in: sessionID)
        switch await send(message, in: sessionID, now: true, through: commands) {
        case .sent: break
        case .refused: queues[sessionID, default: []].insert(message, at: 0)
        case .rejected:
            queues[sessionID, default: []].insert(message.refused, at: 0)
        }
    }

    /// SessionState reads the state of a session from the Store: nil once the store no longer
    /// knows the session.
    public typealias SessionState = @MainActor () -> Hubloo_V1_SessionState?

    /// Sends every waiting message, in order. Each leaves the queue before it is sent, so a second
    /// flush never sends it twice. A message the service refuses for good is marked and kept in its
    /// place, and the flush goes on past it. A message it refuses for now stops the flush: it and
    /// those after it go back to the front of the queue, in their order, and the flush is tried again
    /// after a wait that doubles at each refusal, only once the session is idle. A session the store
    /// no longer knows ends the retries.
    public func flush(_ sessionID: String, through commands: any SessionCommands, state: @escaping SessionState) async {
        if await drain(sessionID, through: commands) == .refused {
            retry(sessionID, through: commands, state: state)
        }
    }

    private func retry(_ sessionID: String, through commands: any SessionCommands, state: @escaping SessionState) {
        guard retries[sessionID] == nil else { return }
        let sleep = sleep
        retries[sessionID] = Task { [weak self] in
            var delay = Self.firstRetry
            while !Task.isCancelled {
                try? await sleep(delay)
                guard let self else { return }
                guard let current = state() else {
                    // The session is gone, and its messages with it.
                    self.queues[sessionID] = nil
                    break
                }
                // A turn in progress ends with the watcher of the end of the turn, or a later retry.
                guard !SessionActivity.isBusy(current) else { continue }
                guard await self.drain(sessionID, through: commands) == .refused else { break }
                delay = min(delay * 2, Self.lastRetry)
            }
            self?.retries[sessionID] = nil
        }
    }

    /// How a drain of the queue ended.
    enum Drain: Equatable {
        /// Everything was sent.
        case sent
        /// The service refused a message for now.
        case refused
        /// The service refused a message for good: sending it again would change nothing.
        case rejected
    }

    /// Sends the queue in order, up to the first message the service refuses for now. A message it
    /// refuses for good is marked and kept in its place, and the ones after it go on.
    private func drain(_ sessionID: String, through commands: any SessionCommands) async -> Drain {
        let waiting = messages(in: sessionID)
        queues[sessionID] = nil
        var kept: [QueuedMessage] = []
        for (index, message) in waiting.enumerated() {
            if message.isRefused {
                kept.append(message)
                continue
            }
            switch await send(message, in: sessionID, now: false, through: commands) {
            case .sent:
                continue
            case .rejected:
                kept.append(message.refused)
            case .refused:
                queues[sessionID] = kept + waiting[index...] + (queues[sessionID] ?? [])
                return .refused
            }
        }
        if !kept.isEmpty { queues[sessionID] = kept + (queues[sessionID] ?? []) }
        return .sent
    }

    /// Whether messages of the session sessionID wait to be sent, the refused ones aside.
    func hasSendable(in sessionID: String) -> Bool {
        messages(in: sessionID).contains { !$0.isRefused }
    }

    /// Sends the queue once a session in the given state no longer works.
    public func sessionChanged(
        _ sessionID: String, to state: Hubloo_V1_SessionState, through commands: any SessionCommands,
        current: @escaping SessionState
    ) async {
        guard !SessionActivity.isBusy(state), hasSendable(in: sessionID) else { return }
        await flush(sessionID, through: commands, state: current)
    }

    /// Follows the state of the session sessionID in the Store while messages wait, so they are sent
    /// when the turn ends even if its screen is closed.
    public func watch(_ sessionID: String, in store: Store, through commands: any SessionCommands) {
        guard watchers[sessionID] == nil else { return }
        watchers[sessionID] = Task { [weak self] in
            let states = Observations { store.session(sessionID)?.state }
            for await state in states {
                guard let self else { return }
                if let state {
                    await self.sessionChanged(sessionID, to: state, through: commands) {
                        store.session(sessionID)?.state
                    }
                }
                if !self.hasSendable(in: sessionID) { break }
            }
            self?.watchers[sessionID] = nil
        }
    }

    /// Sends a message and says how the service took it.
    private func send(_ message: QueuedMessage, in sessionID: String, now: Bool, through commands: any SessionCommands)
        async -> Drain
    {
        do {
            try await commands.sendMessage(sessionID, text: message.text, images: message.images, now: now)
            return .sent
        } catch {
            logger.error("send a queued message: \(error.localizedDescription, privacy: .public)")
            return Self.isPermanent(error) ? .rejected : .refused
        }
    }

    /// Whether an error of the service stays whatever the wait: a session it does not know, a request
    /// it refuses as such. A timeout, too many requests, a server error or a machine out of reach
    /// may pass.
    static func isPermanent(_ error: any Error) -> Bool {
        switch error {
        case StoreError.unknownSession: true
        case let error as APIError: isPermanent(status: error.status)
        case HTTPError.unexpectedStatus(let status): isPermanent(status: status)
        default: false
        }
    }

    private static func isPermanent(status: Int) -> Bool {
        (400..<500).contains(status) && status != 408 && status != 429
    }
}
