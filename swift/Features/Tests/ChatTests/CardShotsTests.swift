import AppKit
import DesignSystem
import FeatureTesting
import Foundation
import ImageIO
import SwiftUI
import Testing
import UniformTypeIdentifiers

@testable import Chat
@testable import Kit

/// The screenshots of the cards: each element of `Cards/` drawn as the conversation draws it, after a
/// message of the user and a tool row, in light and dark, for the owner to check by eye. They run
/// only when HUBLOO_CARD_SHOTS_DIR names the folder to write the PNGs to (`colony run card-shots --
/// all`, or the name of one element); the tests of the cards stay in CardRowsTests.
///
/// A fixture is the JSON of a `Hubloo_V1_Card`, `<element>.json`, and more of an element are
/// `<element>-<case>.json`. The assets it lists are read from the files next to it,
/// `<fixture>.<asset name>`, as the chat holds them once fetched, and the context of the card gives
/// those files to an element that asks for the file of an asset; one without its file draws
/// missing. A card is laid out on a machine of no folder, unless its fixture lists, beside the
/// fields of its card, the files of a worksite (`"worksite": ["src/main.go", "build/"]`, a folder
/// ending with a slash): it is then laid out on this Mac, in a temporary folder `hubloo` holding
/// those files, empty. A card that waits is drawn answered too, `<fixture>-answered`, with the
/// answer and the time its fixture carries; a card that hosts a view is drawn active too,
/// `<fixture>-active`, its view rendered into its slot.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["HUBLOO_CARD_SHOTS_DIR"] != nil))
struct CardShotsTests {
    private static let environment = ProcessInfo.processInfo.environment

    /// The folder the fixtures are read from: one JSON of a `Hubloo_V1_Card` per element.
    private static let fixtures = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .appendingPathComponent("Cards", isDirectory: true)

    /// The fixtures to draw: those of the element HUBLOO_CARD_SHOTS_ONLY names, `<element>.json` and
    /// `<element>-<case>.json`, every fixture otherwise.
    private static var elements: [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: fixtures.path)) ?? []
        let names = files.filter { $0.hasSuffix(".json") }.map { String($0.dropLast(".json".count)) }.sorted()
        guard let only = environment["HUBLOO_CARD_SHOTS_ONLY"], !only.isEmpty else { return names }
        let named = names.filter { $0 == only || $0.hasPrefix("\(only)-") }
        // An element of no fixture fails to read one, rather than draw nothing.
        return named.isEmpty ? [only] : named
    }

    /// The machine the assets of the shots are held under. Each element has a session of its own:
    /// the fixtures draw side by side, and the images of two that list the same asset id never swap.
    private static let machineID = "shots"
    /// The pixels of a point of the PNGs.
    private static let scale: CGFloat = 2

    @MainActor
    @Test(arguments: elements)
    func cardRendersToLightAndDark(element: String) async throws {
        let folder = try #require(Self.environment["HUBLOO_CARD_SHOTS_DIR"])
        let fixture = try Self.fixture(element)
        var card = fixture.card
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let local = try fixture.worksite.map(Self.worksite)
        defer { if let local { try? FileManager.default.removeItem(at: local.deletingLastPathComponent()) } }
        let commands = ShotCommands()
        let context = try Self.context(of: card, element: element, worksite: local, commands: commands)

        try await write(card, name: element, context: context, commands: commands, to: folder)
        let active = CardRowState(isActive: true)
        try await write(
            card, name: "\(element)-active", state: active, context: context, commands: commands, to: folder)
        if card.state == .waiting {
            card.state = .answered
            try await write(card, name: "\(element)-answered", context: context, commands: commands, to: folder)
        }
    }

    /// The card of the fixture of element, and the files of the worksite the fixture lists beside the
    /// fields of its card; nil for a card laid out on a machine of no folder.
    private static func fixture(_ element: String) throws -> (card: Hubloo_V1_Card, worksite: [String]?) {
        let data = try Data(contentsOf: fixtures.appendingPathComponent("\(element).json"))
        var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any], "\(element)")
        var worksite: [String]?
        if let listed = object.removeValue(forKey: "worksite") {
            worksite = try #require(listed as? [String], "the worksite of \(element) lists paths")
        }
        let card = try Hubloo_V1_Card(jsonUTF8Data: JSONSerialization.data(withJSONObject: object))
        return (card, worksite)
    }

    /// A folder `hubloo` in a temporary folder of its own, holding the files and the folders paths
    /// name, relative to it, empty; a path ending with a slash is a folder.
    private static func worksite(_ paths: [String]) throws -> URL {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent("card-shots-\(UUID().uuidString)")
            .appendingPathComponent("hubloo", isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: true)
        for path in paths {
            let url = root.appendingPathComponent(path)
            if path.hasSuffix("/") {
                try manager.createDirectory(at: url, withIntermediateDirectories: true)
            } else {
                try manager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try Data().write(to: url)
            }
        }
        return root
    }

    /// The context of the card of element, with the assets it lists read from the files next to its
    /// fixture, which it also gives an element that asks for the file of an asset, and the commands
    /// the element runs told to commands. It is on this Mac, in worksite, when there is one.
    private static func context(
        of card: Hubloo_V1_Card, element: String, worksite: URL?, commands: ShotCommands
    ) throws -> CardContext {
        let sessionID = "ses_\(element)"
        var ready: [String: Data] = [:]
        var files: [String: URL] = [:]
        var failed: Set<String> = []
        for asset in card.assets where !asset.assetID.isEmpty {
            let file = fixtures.appendingPathComponent("\(element).\(asset.name)")
            if !asset.name.isEmpty, FileManager.default.fileExists(atPath: file.path) {
                ready[asset.assetID] = try Data(contentsOf: file)
                files[asset.assetID] = file
            } else {
                failed.insert(asset.assetID)
            }
        }
        let assets = CardAssets(ready: ready, failed: failed, machineID: machineID, sessionID: sessionID)
        let assetFiles = files
        return CardContext(
            machineID: machineID, sessionID: sessionID, folder: worksite?.path(percentEncoded: false) ?? "",
            isLocal: worksite != nil, assets: assets, perform: { commands.record($0) }, file: { assetFiles[$0] })
    }

    /// Whether the element of card reads the file of one of its assets as it lays it out, the first
    /// frame of a video, and ends that work with a command, which lays it out again.
    private static func readsFile(_ card: Hubloo_V1_Card, context: CardContext) -> Bool {
        card.assets.contains { $0.mediaType.hasPrefix("video/") && context.assets.ready.contains($0.assetID) }
    }

    /// Draws the card in state after a message of the user and a tool row, and writes
    /// `<name>-light.png` and `<name>-dark.png` into folder. An active card is drawn only when it
    /// hosts a view, which is rendered into its slot. A card whose element reads a file as it lays
    /// it out is laid out again after the first command the element runs, as the chat runs it, so
    /// what it read shows.
    @MainActor
    private func write(
        _ card: Hubloo_V1_Card, name: String, state: CardRowState = CardRowState(), context: CardContext,
        commands: ShotCommands, to folder: String
    ) async throws {
        let entry = CardEntry(id: "itm_shots", sessionID: context.sessionID, card: card)
        var state = state
        let hosted = state.isActive ? CardRows.hostedView(entry, state: state, context: context) : nil
        if state.isActive, hosted == nil { return }
        // Laid out away from the main thread, as the conversation lays its rows out: the images of the
        // assets decode there.
        let laid = state
        var strip = await Task.detached { Self.strip(entry, state: laid, context: context) }.value
        if Self.readsFile(card, context: context), commands.commands.isEmpty {
            await eventually("\(name) runs its first command") { !commands.commands.isEmpty }
            for command in commands.commands {
                _ = await CardRows.perform(command, entry: entry, state: &state, context: context)
            }
            let again = state
            strip = await Task.detached { Self.strip(entry, state: again, context: context) }.value
        }
        let slot = strip.slots.first { $0.key == CardCommand.slot(entry.id) }
        for (suffix, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            let named = try #require(NSAppearance(named: appearance))
            var image = try #require(
                RowSnapshot.image(of: strip, appearance: named, scale: Self.scale, background: .surface),
                "\(name) draws nothing")
            if let hosted, let slot {
                let view = try #require(
                    Self.render(hosted, size: slot.frame.size, appearance: named), "\(name) renders no view")
                image = try #require(Self.composite(view, onto: image, at: slot.frame))
            }
            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(suffix).png")
            let destination = try #require(
                CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(destination, image, nil)
            #expect(CGImageDestinationFinalize(destination), "\(name) is not written")
        }
    }

    /// The card of entry laid out after a message of the user and a tool row, as the conversation
    /// lays its rows out: at the width of its column, apart by the gap of its rows, within its sides.
    private static func strip(_ entry: CardEntry, state: CardRowState, context: CardContext) -> RowLayout {
        Zoom.with(.actualSize) { () -> RowLayout in
            let width = Size.chat - Spacing.chatSide * 2
            var builder = ItemBuilder()
            builder.user("Check the release before I ship it.")
            builder.tool("Bash", input: #"{"command":"npm test"}"#)
            let around = TranscriptBuilder().rows(for: builder.items).filter { $0.id.hasPrefix("itm_") }
            let rowContext = RowContext.background(width: width, readingSize: .medium, zoom: .actualSize)
            let english = Locale(identifier: "en")
            let card = CardRows.layout(entry, state: state, context: context, width: width, locale: english)
            let rows = around.map { NativeRows.layout($0, state: RowState(), in: rowContext) } + [card]
            let side = Spacing.chatSide
            var sheet = RowLayout(width: width + side * 2, height: side)
            for (index, row) in rows.enumerated() {
                if index > 0 { sheet.height += Spacing.l }
                sheet.append(row.offset(right: side, down: sheet.height))
                sheet.height += row.height
            }
            sheet.height += side
            return sheet
        }
    }

    /// The view a card hosts, rendered by SwiftUI at size in appearance, as the conversation hosts it.
    @MainActor
    private static func render(_ view: AnyView, size: CGSize, appearance: NSAppearance) -> CGImage? {
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let renderer = ImageRenderer(
            content: view.environment(\.readingSize, .medium).environment(\.zoom, .actualSize)
                .environment(\.colorScheme, isDark ? .dark : .light).frame(width: size.width, height: size.height))
        renderer.scale = scale
        var image: CGImage?
        appearance.performAsCurrentDrawingAppearance { image = renderer.cgImage }
        return image
    }

    /// The image of the strip with the view of a card laid over it in frame, in the points of the
    /// strip from its top.
    private static func composite(_ view: CGImage, onto strip: CGImage, at frame: CGRect) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
                data: nil, width: strip.width, height: strip.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        let height = CGFloat(strip.height)
        context.draw(strip, in: CGRect(x: 0, y: 0, width: CGFloat(strip.width), height: height))
        // The context counts from the bottom of the image, the frame from its top.
        let placed = CGRect(
            x: frame.minX * scale, y: height - frame.maxY * scale, width: frame.width * scale,
            height: frame.height * scale)
        context.draw(view, in: placed)
        return context.makeImage()
    }
}

/// ShotCommands records the commands the element of a card runs on its own, as the work it starts
/// in its layout ends, which the shot then runs as the chat would.
@MainActor
private final class ShotCommands {
    private(set) var commands: [String] = []

    func record(_ command: String) {
        commands.append(command)
    }
}
