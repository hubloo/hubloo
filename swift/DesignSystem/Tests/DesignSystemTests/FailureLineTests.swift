import Foundation
import Testing

@testable import DesignSystem

@Suite struct FailureLineTests {
    @Test func setsACommandInTheFontOfCode() {
        let text = FailureLine(markdown: "Run `hubloo pair` again.").text
        #expect(String(text.characters) == "Run hubloo pair again.")
        let code = text.runs.filter { $0.inlinePresentationIntent == .code }.map { String(text[$0.range].characters) }
        #expect(code == ["hubloo pair"])
        #expect(String(FailureLine("Run `hubloo pair` again.").text.characters) == "Run `hubloo pair` again.")
    }
}
