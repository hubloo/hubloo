import FeatureCore
import Foundation
import Kit
import os

extension ChatModel {
    /// Opens the chat of a sub-agent.
    public func openAgent(_ agentID: String) {
        let agents = TranscriptBuilder.agents(in: items(in: .main))
        openedAgent = agents[agentID]
        guard openedAgent != nil else { return }
        loadedAgent = nil
        let store = store
        let sessionID = sessionID
        Task { [weak self] in
            do {
                try await store.loadItems(for: sessionID, scope: .agent(agentID))
            } catch {
                self?.logger.error("load the items of a sub-agent: \(error.localizedDescription, privacy: .public)")
            }
            self?.loadedAgent = agentID
        }
    }

    /// Goes back to the chat of the session.
    public func closeAgent() {
        openedAgent = nil
    }

    /// Goes back to the chat of the session when request asks it of this session, as a hit of the
    /// search does: it leads to the conversation of the session, never to a sub-agent.
    public func follow(_ request: Navigation.MainChatRequest?) {
        guard request?.sessionID == sessionID else { return }
        closeAgent()
    }
}
