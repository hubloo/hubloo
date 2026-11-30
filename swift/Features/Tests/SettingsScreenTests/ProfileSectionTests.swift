import FeatureCore
import Kit
import Testing

@testable import SettingsScreen

@MainActor @Suite struct ProfileSectionTests {
    private func settings(firstName: String) throws -> SettingsModel {
        let model = SettingsModel(store: KeyValueSettingsStore(store: MemoryKeyValueStore()))
        try model.update { $0.profile.firstName = firstName }
        return model
    }

    @Test func neverSavesABlankFirstName() throws {
        let model = try settings(firstName: "Maxime")
        for typed in ["", "   ", "\n\t"] {
            model.saveFirstName(typed)
            #expect(model.settings.profile.firstName == "Maxime")
        }
    }

    @Test func savesTheFirstNameTrimmed() throws {
        let model = try settings(firstName: "Maxime")
        model.saveFirstName("Jean ")
        #expect(model.settings.profile.firstName == "Jean")
        model.saveFirstName("  Jean-Pierre\n")
        #expect(model.settings.profile.firstName == "Jean-Pierre")
    }
}
