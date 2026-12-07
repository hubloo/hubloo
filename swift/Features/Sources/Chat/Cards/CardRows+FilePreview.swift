import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `preview_file` (`FilePreviewCard`), mapped onto the design system: the thumbnail of
/// its file, made from the copy the service keeps as an asset of the card, the pages or the name of
/// the font in its tag, and the eye of its header. A click on the thumbnail or the eye opens the
/// copy in Quick Look. It hosts no view and sends no answer.
extension CardRows {
    /// The file preview card laid out at width, in the state the reader left it in.
    static func filePreview(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let content = filePreviewContent(entry.card, context: context) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        let header = header(
            entry, default: .filePreview, tag: ConversationLayouts.filePreviewTag(content, locale: locale),
            trailing: ConversationLayouts.filePreviewButtons(content, locale: locale))
        return ConversationLayouts.card(
            header: header, state: displayState(entry, locale: locale), isOpen: state.isOpen,
            isSending: state.isSending,
            buttons: [], actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.filePreviewBody(content, width: $0, locale: locale) }
    }

    /// The file of a card as the design system draws it: its kind, its path when the title does not
    /// say it, the page asked, and its copy as far as the chat fetched it; nil for a card whose
    /// asset is not among its assets or of a kind this app does not preview, which draws its
    /// fallback.
    static func filePreviewContent(_ card: Hubloo_V1_Card, context: CardContext) -> FilePreviewCardContent? {
        guard let asset = filePreviewAsset(card), let kind = filePreviewKind(asset.mediaType) else { return nil }
        let body = card.filePreview
        let file: FilePreviewCardContent.File
        if let data = context.assets.data(asset.assetID) {
            let key = "card-asset/\(context.machineID)/\(context.sessionID)/\(asset.assetID)"
            file = FilePreviewFile.cached(key: key, data: data, kind: kind).map { .ready($0) } ?? .missing
        } else if context.assets.failed.contains(asset.assetID) {
            file = .missing
        } else {
            file = .loading
        }
        let path = body.path.isEmpty || body.path == card.title ? nil : body.path
        return FilePreviewCardContent(kind: kind, path: path, page: Int(body.page), file: file)
    }

    /// The kind of file of a media type, as the service tells it from the content of the file; nil
    /// for one this app does not preview.
    static func filePreviewKind(_ mediaType: String) -> FilePreviewKind? {
        switch mediaType {
        case "application/pdf": .pdf
        case "font/ttf", "font/otf", "font/woff2": .font
        default: nil
        }
    }

    /// The view the file preview card hosts in its slot: none.
    @MainActor
    static func filePreviewView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the file preview card sends: none.
    static func filePreviewAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the file preview card: Quick Look, which opens the copy of its file once
    /// the chat has it, in the panel the chat holds. The state of the card never changes.
    @MainActor
    static func performFilePreview(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        guard command == ConversationLayouts.filePreviewQuickLookCommand, let asset = filePreviewAsset(entry.card),
            context.assets.data(asset.assetID) != nil
        else { return false }
        await context.quickLook([asset.assetID], selected: 0)
        return false
    }

    /// The asset of a card that holds its file.
    private static func filePreviewAsset(_ card: Hubloo_V1_Card) -> Hubloo_V1_CardAsset? {
        let assetID = card.filePreview.assetID
        guard !assetID.isEmpty else { return nil }
        return card.assets.first { $0.assetID == assetID }
    }
}
