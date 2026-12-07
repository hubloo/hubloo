import AppKit
import DesignSystem
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import Chat
@testable import Kit

/// The screenshots of the cards: each element of `Cards/` drawn as the conversation draws it, in
/// light and dark, for the owner to check by eye. They run only when HUBLOO_CARD_SHOTS_DIR names
/// the folder to write the PNGs to (`colony run card-shots -- all`, or the name of one element);
/// the tests of the cards stay in CardRowsTests.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HUBLOO_CARD_SHOTS_DIR"] != nil))
struct CardShotsTests {
    private static let environment = ProcessInfo.processInfo.environment

    /// The folder the fixtures are read from: one JSON of a `Hubloo_V1_Card` per element.
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Cards", isDirectory: true)

    /// The elements to draw: the one HUBLOO_CARD_SHOTS_ONLY names, every fixture otherwise.
    private static var elements: [String] {
        if let only = environment["HUBLOO_CARD_SHOTS_ONLY"], !only.isEmpty { return [only] }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: fixtures.path)) ?? []
        return files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(".json".count)) }.sorted()
    }

    /// The width the conversation lays a card out at: its column less its margins.
    private static var width: CGFloat { Size.chat - Spacing.chatSide * 2 }

    @Test(arguments: elements)
    func cardRendersToLightAndDark(element: String) throws {
        let folder = try #require(Self.environment["HUBLOO_CARD_SHOTS_DIR"])
        let data = try Data(contentsOf: Self.fixtures.appendingPathComponent("\(element).json"))
        var card = try Hubloo_V1_Card(jsonUTF8Data: data)
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)

        try write(card, name: element, to: folder)
        if card.state == .waiting {
            card.state = .answered
            try write(card, name: "\(element)-answered", to: folder)
        }
    }

    /// Draws the card and writes `<name>-light.png` and `<name>-dark.png` into folder.
    private func write(_ card: Hubloo_V1_Card, name: String, to folder: String) throws {
        let entry = CardEntry(id: "itm_shots", sessionID: "ses_shots", card: card)
        let layout = CardRows.layout(
            entry, state: CardRowState(), context: CardContext(), width: Self.width, locale: Locale(identifier: "en"))
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let named = try #require(NSAppearance(named: appearance))
            let image = try #require(
                RowSnapshot.image(of: layout, appearance: named, scale: 2, background: .surface),
                "\(name) draws nothing")
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(suffix).png")
            let destination = try #require(
                CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination), "\(name) is not written")
        }
    }
}
