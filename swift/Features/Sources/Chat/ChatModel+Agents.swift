import Foundation
import Kit
import os

extension ChatModel {
    /// Opens the chat of a sub-agent.
    public func openAgent(_ agentID: String) {
        let agents = TranscriptBuilder.agents(in: items(in: .main))
        openedAgent = agents[agentID]
        guard openedAgent != nil else { return }
        agentDirectory = TranscriptBuilder.directory(of: agents.values)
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
}
