import DesignSystem
import Foundation
import Kit
import SwiftProtobuf
import SwiftUI

/// The card of `annotate_image` (`AnnotationCard`), mapped onto the design system: the image the
/// agent asks the user to mark up. Waiting, it shows its image under its title, then, once the
/// reader clicks it, the editor in its slot, whose marks the card keeps in its state through
/// `performAnnotation`; its footer offers the chrome's "Cancel", which declines at once, and "Send",
/// which sends the marks kept. Answered, its line says how many marks the user drew, and opened, the
/// image with the marks and their notes.
extension CardRows {
    /// The command the editor hands its marks to the card with, followed by them as the JSON of an
    /// `AnnotationAnswer`.
    static let annotationMarksCommand = "card/annotation/marks/"
    /// The key the state of the card keeps the marks drawn so far under, the JSON of an
    /// `AnnotationAnswer`.
    static let annotationMarksKey = "marks"

    /// The annotation card laid out at width, in the state the reader left it in.
    static func annotation(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        let card = entry.card
        let isWaiting = card.state == .waiting
        let marks = isWaiting ? annotationMarks(state) : annotationMarks(card.answer.annotation)
        let summary = ConversationLayouts.annotationSummary(
            markCount: card.answer.annotation.marks.count, locale: locale)
        return ConversationLayouts.card(
            header: header(entry, default: .annotation),
            state: displayState(entry, summary: summary, locale: locale), isOpen: state.isOpen,
            footer: isWaiting ? annotationFooter(locale: locale) : nil, width: width, locale: locale
        ) { bodyWidth in
            let pixelSize = annotationPixelSize(card)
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
                height: ConversationLayouts.annotationEditorHeight(pixelSize: pixelSize, width: bodyWidth),
                poster: poster, isActive: state.isActive, width: bodyWidth, locale: locale)
        }
    }

    /// The view the annotation card hosts in its slot while it waits: the editor, which starts from
    /// the marks the card keeps and hands it each change.
    @MainActor
    static func annotationView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        let card = entry.card
        guard card.state == .waiting else { return nil }
        let assetID = card.annotation.assetID
        let assets = context.assets
        return AnyView(
            AnnotationEditor(
                pixelSize: annotationPixelSize(card), marks: annotationMarks(state),
                image: { assets.image(assetID, maxPixelSize: $0) }
            ) { marks in
                Task { await relay(annotationCommand(marks), context: context) }
            })
    }

    /// The answer the annotation card sends: the marks it keeps, in the order drawn, but for words
    /// left empty, which the card takes none of; nil while it keeps none.
    static func annotationAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        let marks = annotationProtoMarks(annotationMarks(state)).filter {
            $0.shape != .text || !$0.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard !marks.isEmpty else { return nil }
        return .with { $0.annotation = .with { $0.marks = Array(marks.prefix(AnnotationLimits.marks)) } }
    }

    /// Runs a command of the annotation card: the marks of its editor, which it keeps while it
    /// waits. Returns whether they changed.
    @MainActor
    static func performAnnotation(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        guard entry.card.state == .waiting, command.hasPrefix(annotationMarksCommand) else { return false }
        let marks = String(command.dropFirst(annotationMarksCommand.count))
        guard state.element[annotationMarksKey] != marks else { return false }
        state.element[annotationMarksKey] = marks
        return true
    }

    // MARK: - Mapping

    /// The size in pixels of the image of a card, as its asset gives it; zero when the service could
    /// not measure it.
    static func annotationPixelSize(_ card: Hubloo_V1_Card) -> CGSize {
        guard let asset = card.assets.first(where: { $0.assetID == card.annotation.assetID }) else { return .zero }
        return CGSize(width: Int(asset.width), height: Int(asset.height))
    }

    /// The marks the state of a card keeps, none when it keeps none it reads.
    static func annotationMarks(_ state: CardRowState) -> [AnnotationMark] {
        guard let json = state.element[annotationMarksKey],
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

    /// The footer of a waiting annotation card.
    private static func annotationFooter(locale: Locale) -> CardFooter {
        ConversationLayouts.annotationFooter(locale: locale)
    }

    /// Hands a command of the editor to the card, which `performAnnotation` keeps in its state, laid
    /// out again.
    @MainActor
    private static func relay(_ command: String, context: CardContext) async {
        // The hosted views reach their card through `CardContext.perform`, which the base adds.
        _ = (command, context)
    }
}
