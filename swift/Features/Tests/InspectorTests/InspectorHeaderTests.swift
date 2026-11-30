import Testing

@testable import Inspector

@MainActor @Suite struct InspectorHeaderTests {
    @Test func theHeaderNamesTheMachine() {
        #expect(InspectorHeader.name("MacBook Pro") == "MacBook Pro")
    }

    @Test func aMachineWithoutANameIsLeftOut() {
        #expect(InspectorHeader.name(nil) == nil)
        #expect(InspectorHeader.name("") == nil)
        #expect(InspectorHeader.name("  ") == nil)
    }
}
