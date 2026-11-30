import Foundation
import Kit
import Observation
import os

/// QueuedMessage is a message written while the agent works, held by the app until the turn ends.
public struct QueuedMessage: Sendable, Equatable, Identifiable {
    public let id: UUID
    public let text: String

    public init(id: UUID = UUID(), text: String) {
        self.id = id
        self.text = text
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
    @ObservationIgnored private let logger = Logger(subsystem: "com.hubloo.app", category: "composer")

    public init() {}

    /// The messages waiting in the session sessionID, in the order they were written.
    public func messages(in sessionID: String) -> [QueuedMessage] {
        queues[sessionID] ?? []
    }

    /// Queues a message in the session sessionID.
    public func enqueue(_ text: String, in sessionID: String) {
        queues[sessionID, default: []].append(QueuedMessage(text: text))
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
        if await !send(message, in: sessionID, now: true, through: commands) {
            queues[sessionID, default: []].insert(message, at: 0)
        }
    }

    /// Sends every waiting message, in order. Each leaves the queue before it is sent, so a second
    /// flush never sends it twice. The first one the service refuses stops the flush: it and those
    /// after it go back to the front of the queue, in their order.
    public func flush(_ sessionID: String, through commands: any SessionCommands) async {
        var waiting = messages(in: sessionID)
        queues[sessionID] = nil
        while !waiting.isEmpty {
            let message = waiting.removeFirst()
            guard await send(message, in: sessionID, now: false, through: commands) else {
                queues[sessionID] = [message] + waiting + (queues[sessionID] ?? [])
                return
            }
        }
    }

    /// Sends the queue once a session in the given state no longer works.
    public func sessionChanged(
        _ sessionID: String, to state: Hubloo_V1_SessionState, through commands: any SessionCommands
    )
        async
    {
        guard !SessionActivity.isBusy(state), !messages(in: sessionID).isEmpty else { return }
        await flush(sessionID, through: commands)
    }

    /// Follows the state of the session sessionID in the Store while messages wait, so they are sent
    /// when the turn ends even if its screen is closed.
    public func watch(_ sessionID: String, in store: Store, through commands: any SessionCommands) {
        guard watchers[sessionID] == nil else { return }
        watchers[sessionID] = Task { [weak self] in
            let states = Observations { store.session(sessionID)?.state }
            for await state in states {
                guard let self else { return }
                if let state { await self.sessionChanged(sessionID, to: state, through: commands) }
                if self.messages(in: sessionID).isEmpty { break }
            }
            self?.watchers[sessionID] = nil
        }
    }

    /// Sends a message and says whether the service took it.
    private func send(_ message: QueuedMessage, in sessionID: String, now: Bool, through commands: any SessionCommands)
        async -> Bool
    {
        do {
            try await commands.sendMessage(sessionID, text: message.text, now: now)
            return true
        } catch {
            logger.error("send a queued message: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
