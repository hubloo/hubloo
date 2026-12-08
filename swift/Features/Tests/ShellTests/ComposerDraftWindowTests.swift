import AppKit
import FeatureCore
import Testing

@testable import Shell

/// What is written in the composer of a chat, and not sent, waits for the user to come back to it
/// from another session.
@MainActor @Suite struct ComposerDraftWindowTests {
    @Test func aChatComesBackWithWhatWasWrittenInItsComposer() async throws {
        let app = FocusWindow(on: .session("s1"))
        let composer = try await app.focused()
        composer.insertText("Half a thought", replacementRange: NSRange(location: 0, length: 0))
        try await app.settle { $0.navigation.composerDrafts.draft(of: "s1")?.text == "Half a thought" }

        app.navigation.open("s3")
        try await app.settle { $0.fields.count == 1 && $0.fields.first?.string.isEmpty == true }
        app.navigation.open("s1")
        try await app.settle { $0.fields.count == 1 && $0.fields.first?.string == "Half a thought" }
    }
}
