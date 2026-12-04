import Composer
import DesignSystem
import FeatureCore
import FeatureTesting
import Testing

@testable import Chat
@testable import Kit

/// When a chat takes the files dropped on its card: while its composer shows its text.
@MainActor
@Suite struct ChatFileDropTests {
    private func model(permission: Bool = false) -> ChatModel {
        var session = PreviewFixtures.session(ChatPreviewData.sessionID, "Auth", cwd: "/repo", state: .waiting)
        if permission {
            session.pendingPermissions = [
                .with {
                    $0.requestID = "req_1"
                    $0.toolName = "Bash"
                    $0.inputJson = #"{"command":"ls"}"#
                }
            ]
        }
        var builder = ItemBuilder()
        builder.user("un")
        builder.text("réponse")
        builder.tool("Agent", input: #"{"subagent_type":"Explore"}"#)
        let store = Store(
            snapshot: StoreSnapshot(machines: ["m": .init(sessions: [session], items: [session.id: builder.items])]))
        return ChatModel(sessionID: session.id, store: store, commands: NoCommands(), history: RecordingHistory())
    }

    @Test func anOpenChatTakesFiles() {
        #expect(model().takesFiles)
    }

    @Test func aChatTakesNoFilesWhileAQuestionOfTheAgentReplacesTheText() {
        let model = model(permission: true)
        #expect(model.composer.prompt != nil)
        #expect(!model.takesFiles)
    }

    @Test func aChatTakesNoFilesDuringTheRewindNorInTheChatOfASubAgent() {
        let model = model()
        model.startRewind()
        #expect(model.rewind != nil)
        #expect(!model.takesFiles, "the dock of the rewind replaces the text")

        model.cancelRewind()
        model.openAgent("tu_3")
        #expect(model.openedAgent != nil)
        #expect(!model.takesFiles, "the chat of a sub-agent has no composer")
    }
}
