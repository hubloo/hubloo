import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `annotate_image` (`AnnotationCard`), mapped onto the design system: it draws its
/// fallback, hosts no view, sends no answer and takes no command of its own.
extension CardRows {
    /// The annotation card laid out at width, in the state the reader left it in.
    static func annotation(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        fallback(entry, state: state, width: width, locale: locale)
    }

    /// The view the annotation card hosts in its slot: none.
    @MainActor
    static func annotationView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the annotation card sends: none.
    static func annotationAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the annotation card: it takes none.
    @MainActor
    static func performAnnotation(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        false
    }
}
