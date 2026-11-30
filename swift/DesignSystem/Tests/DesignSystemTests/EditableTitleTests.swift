import Testing

@testable import DesignSystem

@Suite struct EditableTitleTests {
    @Test func keepsOnlyAChangedNonEmptyTitle() {
        #expect(EditableTitle.committedTitle("  Nouveau  ", from: "Ancien") == "Nouveau")
        #expect(EditableTitle.committedTitle("Ancien", from: "Ancien") == nil)
        #expect(EditableTitle.committedTitle("   ", from: "Ancien") == nil)
    }
}
