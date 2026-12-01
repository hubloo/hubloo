import SwiftUI
import Testing
import Vision

@testable import DesignSystem

/// The same view, drawn off screen in the locale of its environment, then read back as text: it
/// speaks English, French, and English again for a language the app lacks. The cases run one at a
/// time: drawing off screen and reading back with Vision, several at once, has crashed the process.
@MainActor @Suite(.serialized) struct LanguageTests {
    @Test(arguments: [("en", true), ("fr", false), ("de", true), ("fr-CA", false)])
    func aViewSpeaksTheLanguageOfItsLocale(identifier: String, speaksEnglish: Bool) async throws {
        let text = try await read(PastedTextPill(lineCount: 3), locale: Locale(identifier: identifier))
        #expect(text.contains(speaksEnglish ? "pasted text" : "texte coll"), "\(text)")
        #expect(text.contains(speaksEnglish ? "3 lines" : "3 lignes"), "\(text)")
    }

    @Test func aPluralAgreesWithItsCount() async throws {
        let english = try await read(PastedTextPill(lineCount: 1), locale: Locale(identifier: "en"))
        #expect(english.contains("1 line") && !english.contains("lines"), "\(english)")
        let french = try await read(PastedTextPill(lineCount: 1), locale: Locale(identifier: "fr"))
        #expect(french.contains("1 ligne") && !french.contains("lignes"), "\(french)")
    }

    /// The title other views draw for a pasted text, such as the rows of the conversation.
    @Test func thePastedTextTitleSpeaksTheLanguageOfItsLocale() {
        #expect(PastedTextPill.title(lineCount: 1, locale: Locale(identifier: "en")) == "Pasted text · 1 line")
        #expect(PastedTextPill.title(lineCount: 1240, locale: Locale(identifier: "en")) == "Pasted text · 1,240 lines")
        #expect(PastedTextPill.title(lineCount: 3, locale: Locale(identifier: "fr")) == "Texte collé · 3 lignes")
        #expect(PastedTextPill.title(lineCount: 3, locale: Locale(identifier: "de")) == "Pasted text · 3 lines")
    }

    /// read draws view in locale, with no window, and returns the text it shows, lowercased.
    private func read(_ view: some View, locale: Locale) async throws -> String {
        let renderer = ImageRenderer(
            content: view.environment(\.locale, locale).padding(Spacing.l).background(Color.white))
        renderer.scale = 3
        let image = try #require(renderer.cgImage)
        let observations = try await RecognizeTextRequest().perform(on: image)
        return observations.compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ").lowercased()
    }
}
