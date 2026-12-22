import Foundation
import Testing

@testable import DesignSystem

@Suite struct BoardTests {
    @Test func theNamesOfTheStagesFollowTheLanguage() {
        let english = Stage.allCases.map { $0.titleResource.string(in: Locale(identifier: "en")) }
        let french = Stage.allCases.map { $0.titleResource.string(in: Locale(identifier: "fr")) }

        #expect(english == ["To do", "In progress", "Blocked", "To review", "Complete"])
        #expect(french == ["À faire", "En cours", "Bloquée", "À valider", "Fini"])
    }

    @Test func aBlockIsAsTallAsItsLongerColumn() {
        #expect(WorkSummary(id: "1", name: "Empty").lineCount == 1)
        #expect(WorkSummary(id: "1", name: "Counted", meta: [MetaLine(.checklist, "1/2")]).lineCount == 2)
        #expect(WorkSummary(id: "1", name: "Started", age: "2m", stage: .running).lineCount == 2)
        #expect(WorkSummary(id: "1", name: "Aged", age: "2m").lineCount == 1)
    }

    @Test func aTextEditedInPlaceIsKeptWhenItChanged() {
        #expect(EditableText.kept(" Share a ride \n", from: "Share") == "Share a ride")
        #expect(EditableText.kept(" Share ", from: "Share") == nil)
        #expect(EditableText.kept("  ", from: "Share")?.isEmpty == true, "an emptied text is the reader's to judge")
    }
}
