import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The file preview card: its file mapped onto the thumbnail of the design system from the asset
/// the chat fetched, and the commands it takes.
extension CardRowsTests {
    static let releaseNotesID = "ast_01kc8rfz2w9q4m7v3n5t6y8x0e"

    /// The release notes the screenshots draw: a PDF of three pages.
    static func releaseNotes() throws -> Data {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Cards", isDirectory: true)
        return try Data(contentsOf: folder.appendingPathComponent("file_preview.release-notes-1.8.2.pdf"))
    }

    /// A card of `preview_file` showing the asset assetID of mediaType at path.
    static func filePreview(
        path: String = "docs/release-notes-1.8.2.pdf", title: String = "Release notes, v1.8.2", page: Int32 = 2,
        mediaType: String = "application/pdf", assetID: String = releaseNotesID
    ) -> Hubloo_V1_Card {
        .with {
            $0.cardID = "crd_6"
            $0.toolName = "preview_file"
            $0.title = title
            $0.fallbackText = "\(path), page \(page)"
            $0.symbol = "doc.richtext"
            $0.state = .shown
            $0.assets = [
                .with {
                    $0.assetID = assetID
                    $0.mediaType = mediaType
                    $0.name = (path as NSString).lastPathComponent
                }
            ]
            $0.filePreview = .with {
                $0.path = path
                $0.assetID = assetID
                $0.page = page
            }
        }
    }

    /// The context of a card whose asset assetID the chat fetched as data, unique to the test, which
    /// tells quickLook the assets it is asked to show.
    static func context(
        _ data: [String: Data] = [:], failed: Set<String> = [],
        quickLook: @escaping @MainActor @Sendable ([String], Int) async -> Void = { _, _ in }
    ) -> CardContext {
        let sessionID = "ses_\(UUID().uuidString)"
        return CardContext(
            machineID: "m", sessionID: sessionID,
            assets: CardAssets(ready: data, failed: failed, machineID: "m", sessionID: sessionID), quickLook: quickLook)
    }

    /// The assets a context was asked to show in Quick Look, the selected one apart.
    @MainActor
    final class FilePreviewQuickLooks {
        var shown: [[String]] = []
        var selected: [Int] = []
    }

    @Test func aFilePreviewMapsItsFileOntoTheDesignSystem() throws {
        let card = Self.filePreview()
        let ready = Self.context([Self.releaseNotesID: try Self.releaseNotes()])

        let content = try #require(CardRows.filePreviewContent(card, context: ready))

        #expect(content.kind == .pdf && content.page == 2 && content.path == "docs/release-notes-1.8.2.pdf")
        guard case .ready(let file) = content.file else {
            Issue.record("the fetched PDF is not read")
            return
        }
        #expect(file.pageCount == 3)
        #expect(CardRows.filePreviewContent(card, context: Self.context())?.file == .loading, "on its way")
        let failed = Self.context(failed: [Self.releaseNotesID])
        #expect(CardRows.filePreviewContent(card, context: failed)?.file == .missing, "never came")
        let broken = Self.context([Self.releaseNotesID: Data("not a PDF".utf8)])
        #expect(CardRows.filePreviewContent(card, context: broken)?.file == .missing, "not a PDF")
        let named = Self.filePreview(path: "out/report.pdf", title: "out/report.pdf")
        #expect(CardRows.filePreviewContent(named, context: ready)?.path == nil, "the title says the path")

        #expect(CardRows.filePreviewKind("application/pdf") == .pdf)
        #expect(CardRows.filePreviewKind("image/svg+xml") == nil, "an SVG has no preview")
        #expect(["font/ttf", "font/otf", "font/woff2"].allSatisfy { CardRows.filePreviewKind($0) == .font })
        #expect(CardRows.filePreviewKind("image/png") == nil, "an image is the card of show_image")
        var lost = card
        lost.filePreview.assetID = "ast_other"
        #expect(CardRows.filePreviewContent(lost, context: ready) == nil, "an asset the card does not list")
    }

    @Test func aFilePreviewCardDrawsItsPageAndOpensItInQuickLook() throws {
        let card = Self.filePreview()
        let context = Self.context([Self.releaseNotesID: try Self.releaseNotes()])

        let laid = CardRows.layout(
            Self.entry(card), state: CardRowState(), context: context, width: 500, locale: Self.english)

        #expect(texts(laid).contains("Release notes, v1.8.2") && texts(laid).contains("· Page 2 of 3"))
        #expect(texts(laid).contains("docs/release-notes-1.8.2.pdf"), "the path under the page")
        #expect(!texts(laid).contains("docs/release-notes-1.8.2.pdf, page 2"), "the page, not the fallback")
        #expect(laid.imageCount == 1)
        let quickLook = laid.hits.filter { $0.action == .command(ConversationLayouts.filePreviewQuickLookCommand) }
        #expect(quickLook.count == 2, "the eye of the header and the page")
        #expect(laid.spokenText.contains("Preview of page 2 of 3, docs/release-notes-1.8.2.pdf"))

        let unknown = Self.filePreview(mediaType: "image/png")
        let fallback = CardRows.layout(
            Self.entry(unknown), state: CardRowState(), context: context, width: 500, locale: Self.english)
        #expect(texts(fallback).contains("docs/release-notes-1.8.2.pdf, page 2"), "a kind it does not know")
    }

    @MainActor
    @Test func quickLookShowsTheCopyOfTheFileAndChangesNoState() async throws {
        let entry = Self.entry(Self.filePreview())
        var state = CardRowState()
        let looks = FilePreviewQuickLooks()
        let record: @MainActor @Sendable ([String], Int) async -> Void = { ids, selected in
            looks.shown.append(ids)
            looks.selected.append(selected)
        }
        let ready = Self.context([Self.releaseNotesID: try Self.releaseNotes()], quickLook: record)

        let other = await CardRows.perform("card/file-preview/other", entry: entry, state: &state, context: ready)
        let early = await CardRows.perform(
            ConversationLayouts.filePreviewQuickLookCommand, entry: entry, state: &state,
            context: Self.context(quickLook: record))
        let quickLook = await CardRows.perform(
            ConversationLayouts.filePreviewQuickLookCommand, entry: entry, state: &state, context: ready)

        #expect(looks.shown == [[Self.releaseNotesID]] && looks.selected == [0], "once the file came, and only it")
        #expect(!other && !early && !quickLook && state == CardRowState(), "Quick Look changes no state")
        #expect(CardRows.filePreviewAnswer(for: entry, state: state, context: Self.context()) == nil)
        #expect(CardRows.filePreviewView(entry, state: state, context: Self.context()) == nil)
    }
}
