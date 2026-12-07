import DesignSystem
import Foundation
import Kit
import SwiftProtobuf
import SwiftUI

/// The card of `annotate_image` (`AnnotationCard`), mapped onto the design system: the image the
/// agent asks the user to mark up. Waiting, it shows its image under its title, then, once the
/// reader clicks it, the editor in its slot, which hands its marks to the card through
/// `context.perform`, kept in its state by `performAnnotation`; its footer offers the chrome's
/// "Cancel", which declines at once, and "Send", which sends the marks kept, dimmed while there are
/// none. Answered, its line says how many marks the user drew, and opened, the image with the marks
/// and their notes. The marks are in pixels of the image as it shows, its orientation applied.
extension CardRows {
    /// The command the editor hands its marks to the card with, followed by them as the JSON of an
    /// `AnnotationAnswer`.
    static let annotationMarksCommand = "card/annotation/marks/"

    /// The annotation card laid out at width, in the state the reader left it in.
    static func annotation(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        let card = entry.card
        let isWaiting = card.state == .waiting
        let marks = isWaiting ? annotationMarks(state, of: card) : annotationMarks(card.answer.annotation)
        let summary = ConversationLayouts.annotationSummary(
            markCount: card.answer.annotation.marks.count, locale: locale)
        let hasMarks = annotationAnswer(for: entry, state: state, context: context) != nil
        return ConversationLayouts.card(
            header: header(entry, default: .annotation),
            state: displayState(entry, summary: summary, locale: locale, decline: .cancel(locale: locale)),
            isOpen: state.isOpen, isSending: state.isSending,
            buttons: isWaiting ? ConversationLayouts.annotationButtons(hasMarks: hasMarks, locale: locale) : [],
            actions: actionButtons(entry), width: width, locale: locale
        ) { bodyWidth in
            let pixelSize = annotationPixelSize(card, assets: context.assets)
            let size = ConversationLayouts.annotationImageSize(pixelSize: pixelSize, width: bodyWidth)
            let content = AnnotationCardContent(
                pixelSize: pixelSize,
                image: context.assets.image(
                    card.annotation.assetID, maxPixelSize: ConversationLayouts.annotationPixelBound(size)),
                marks: marks, invitesMarks: isWaiting && !state.isActive)
            let poster = ConversationLayouts.annotationBody(content, width: bodyWidth, locale: locale)
            guard isWaiting else { return poster }
            return CardBody.slot(
                entryID: entry.id,
                height: ConversationLayouts.annotationEditorHeight(
                    pixelSize: pixelSize, width: bodyWidth, readingSize: context.readingSize),
                poster: poster, isActive: state.isActive,
                activateLabel: ConversationLayouts.annotationActivateLabel(locale: locale), width: bodyWidth)
        }
    }

    /// The view the annotation card hosts in its slot while it waits: the editor, which starts from
    /// the marks the card keeps and hands it each change. It is keyed by the image, so a card
    /// replaced with another image starts a new editor.
    @MainActor
    static func annotationView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        let card = entry.card
        guard card.state == .waiting else { return nil }
        let assetID = card.annotation.assetID
        let assets = context.assets
        return AnyView(
            AnnotationEditor(
                pixelSize: annotationPixelSize(card, assets: assets), marks: annotationMarks(state, of: card),
                image: { assets.image(assetID, maxPixelSize: $0) },
                onChange: { marks in Task { await context.perform(annotationCommand(marks)) } }
            )
            .id(assetID))
    }

    /// The answer the annotation card sends: the marks it keeps, in the order drawn, but for words
    /// left empty, which the card takes none of; nil while it keeps none.
    static func annotationAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        let marks = annotationProtoMarks(annotationMarks(state, of: entry.card)).filter {
            $0.shape != .text || !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !marks.isEmpty else { return nil }
        return .with { $0.annotation = .with { $0.marks = Array(marks.prefix(AnnotationLimits.marks)) } }
    }

    /// Runs a command of the annotation card: the marks of its editor, which it keeps while it
    /// waits, under the image they were drawn on. Returns whether they changed.
    @MainActor
    static func performAnnotation(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        guard entry.card.state == .waiting, command.hasPrefix(annotationMarksCommand) else { return false }
        let kept = [annotationMarksKey(entry.card): String(command.dropFirst(annotationMarksCommand.count))]
        guard state.element != kept else { return false }
        state.element = kept
        return true
    }

    // MARK: - Mapping

    /// The key the state of a card keeps the marks drawn on its image under, the JSON of an
    /// `AnnotationAnswer`: named by the image, so the marks of a card replaced with another image are
    /// not read on the new one.
    static func annotationMarksKey(_ card: Hubloo_V1_Card) -> String {
        "marks/\(card.annotation.assetID)"
    }

    /// The size in pixels of the image of a card as it shows: the size its asset gives, turned when
    /// the bytes of the image say to turn it; zero when the service could not measure it.
    static func annotationPixelSize(_ card: Hubloo_V1_Card, assets: CardAssets) -> CGSize {
        guard let asset = card.assets.first(where: { $0.assetID == card.annotation.assetID }) else { return .zero }
        return ConversationLayouts.annotationOrientedSize(
            CGSize(width: Int(asset.width), height: Int(asset.height)), data: assets.data(asset.assetID))
    }

    /// The marks the state of a card keeps for its image, none when it keeps none it reads.
    static func annotationMarks(_ state: CardRowState, of card: Hubloo_V1_Card) -> [AnnotationMark] {
        guard let json = state.element[annotationMarksKey(card)],
            let kept = try? Hubloo_V1_AnnotationAnswer(jsonString: json)
        else { return [] }
        return annotationMarks(kept)
    }

    /// The marks of an answer as the design system draws them; a mark of a shape this app does not
    /// know, as a newer service may send, is left out.
    static func annotationMarks(_ answer: Hubloo_V1_AnnotationAnswer) -> [AnnotationMark] {
        answer.marks.compactMap { mark in
            let shape: AnnotationShape
            switch mark.shape {
            case .box: shape = .box
            case .arrow: shape = .arrow
            case .pen: shape = .pen
            case .text: shape = .text
            case .unspecified, .UNRECOGNIZED: return nil
            }
            return AnnotationMark(
                shape: shape, points: mark.points.map { CGPoint(x: Int($0.x), y: Int($0.y)) }, note: mark.note)
        }
    }

    /// The marks of the design system as the answer carries them, their points in whole pixels.
    static func annotationProtoMarks(_ marks: [AnnotationMark]) -> [Hubloo_V1_AnnotationMark] {
        marks.map { mark in
            .with {
                $0.shape =
                    switch mark.shape {
                    case .box: .box
                    case .arrow: .arrow
                    case .pen: .pen
                    case .text: .text
                    }
                $0.points = mark.points.map { point in
                    .with {
                        $0.x = Int32(clamping: Int(point.x.rounded()))
                        $0.y = Int32(clamping: Int(point.y.rounded()))
                    }
                }
                $0.note = mark.note
            }
        }
    }

    /// The command that hands the card the marks of its editor.
    static func annotationCommand(_ marks: [AnnotationMark]) -> String {
        let kept = Hubloo_V1_AnnotationAnswer.with { $0.marks = annotationProtoMarks(marks) }
        return annotationMarksCommand + ((try? kept.jsonString()) ?? "{}")
    }
}
