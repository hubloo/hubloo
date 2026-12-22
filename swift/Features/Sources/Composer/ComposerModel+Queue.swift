import DesignSystem
import FeatureCore
import Foundation
import Kit
import os

/// The messages written while the agent works, waiting in its queue until it takes them: listed in
/// the order they were sent, each can be sent now, edited or removed.
extension ComposerModel {
    private static let queueLogger = Logger(subsystem: "com.hubloo.app", category: "composer")

    /// The messages waiting in the queue of the agent, in the order they were sent: among the items
    /// of its own agent, or of every agent until those load.
    public var queuedMessages: [QueuedMessage] {
        let scope: ItemScope = store.items(for: sessionID, scope: .main) == nil ? .all : .main
        let store = store
        let sessionID = sessionID
        return queue.messages(
            in: store.items(for: sessionID, scope: scope) ?? [], scope: scope,
            revision: store.itemsRevision(for: sessionID, scope: scope)
        ) { old in store.itemsChange(for: sessionID, scope: scope, since: old) }
    }

    /// Has the agent take a waiting message at once, as the send-now key of Claude Code does: the
    /// turn under way makes way for it, and the messages waiting go with it, in the order they were
    /// sent. One the agent took meanwhile is answered where it stands. A service that predates the
    /// command stops the turn instead, the agent then taking the messages waiting.
    public func sendNow(_ message: QueuedMessage) async {
        do {
            _ = try await commands.sendNow(sessionID, clientMessageID: message.clientMessageID)
        } catch let error as APIError where error.status == 404 && error.code == "NOT_FOUND" {
            await stop()
        } catch {
            Self.queueLogger.error("send a message now: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Takes a waiting message out of the queue; one the agent took meanwhile stays.
    public func remove(_ message: QueuedMessage) async {
        if await withdraw(message) {
            _ = commands.takeImagesSent(sessionID, clientMessageID: message.clientMessageID)
        }
    }

    /// Takes a waiting message out of the queue and puts its text and its images back in the
    /// composer, after what it holds, to edit and send again; one the agent took meanwhile stays
    /// where it is. Images the app no longer holds as they were sent come back as the previews the
    /// service kept of them, marked so.
    public func edit(_ message: QueuedMessage) async {
        guard await withdraw(message) else { return }
        let draft = Self.draft(joining: [text, message.text])
        let sent = commands.takeImagesSent(sessionID, clientMessageID: message.clientMessageID)
        guard !sent.isEmpty else {
            edit(draft, images: message.images.map { .data($0.data) })
            return
        }
        edit(draft)
        var back = images
        for image in sent.compactMap(AttachedImage.init(sent:))
        where MessageImage.fit(back.map(\.image) + [image.image]) {
            back.append(image)
        }
        attachments.restore(back)
    }

    /// Takes a waiting message out of the queue, and returns whether it left it; one another agent or
    /// the service sent is not the user's to take back.
    private func withdraw(_ message: QueuedMessage) async -> Bool {
        guard message.sender == nil else { return false }
        do {
            return try await commands.withdrawMessage(sessionID, clientMessageID: message.clientMessageID)
        } catch {
            Self.queueLogger.error("withdraw a message: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
