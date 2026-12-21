import FeatureCore
import Kit
import Testing

@testable import Shell

@MainActor
@Suite struct ToolsAndEditsCommandTests {
    @Test func theMenuSaysWhatAClickDoes() {
        #expect(ToolsAndEditsCommand.menuTitle(isShown: true) == "Hide Tools and Edits")
        #expect(ToolsAndEditsCommand.menuTitle(isShown: false) == "Show Tools and Edits")
    }

    @Test func eachPressTurnsTheSettingTheSettingsShow() {
        let settings = SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore()))
        #expect(ToolsAndEditsCommand.isShown(in: settings), "the chats show the work of the agent at first")
        ToolsAndEditsCommand.toggle(settings)
        #expect(!settings.settings.appearance.showToolsAndEdits)
        #expect(!ToolsAndEditsCommand.isShown(in: settings))
        ToolsAndEditsCommand.toggle(settings)
        #expect(settings.settings.appearance.showToolsAndEdits)
    }
}
