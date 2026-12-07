import Foundation

/// CardFoldUnit is what the fold of a card counts, which its line names: the lines of a diff or of
/// a snippet, the rows of a table. A body that counts something else adds its case here, with its
/// plural in `Localizable.xcstrings`.
public enum CardFoldUnit: Sendable, Hashable, CaseIterable {
    case lines
    case rows
}

#if os(macOS)
    import AppKit

    extension CardBody {
        // An element calls it with what its body holds, one value each.
        // swiftlint:disable function_parameter_count
        /// The grey line under a content a body cuts, as the transcript draws it under a long block
        /// of code: a chevron, then "Show all 24 rows" while the content shows its first shown of
        /// total, "Show less" once isOpen, in the language of locale. A click runs command, a
        /// command of the element that keeps whether the content is open in its state
        /// (`CardRowState.element`). It starts a hairline under the content it follows: the body
        /// appends it right under the content, at the left of the body. Nothing when the content
        /// holds no more than it shows.
        ///
        ///     let fold = CardBody.fold(
        ///         shown: 8, total: rows.count, unit: .rows, isOpen: isOpen, command: "card/table/fold",
        ///         width: width, locale: locale)
        ///     body.append(fold.offset(down: body.height))
        ///     body.height += fold.height
        public static func fold(
            shown: Int, total: Int, unit: CardFoldUnit, isOpen: Bool, command: String, width: CGFloat, locale: Locale
        ) -> RowLayout {
            guard total > shown else { return .empty(width: width) }
            let title = foldTitle(total: total, unit: unit, isOpen: isOpen, locale: locale)
            let laid = FoldFooterLayout(title: title, isExpanded: isOpen).layout(at: CGPoint(x: 0, y: Spacing.xxxs))
            return RowLayout(
                width: width, height: laid.frame.maxY, items: laid.items,
                hits: [RowHit(laid.frame, action: .command(command), label: title, isExpanded: isOpen)])
        }
        // swiftlint:enable function_parameter_count

        /// What the fold of a content of total says: "Show all 24 rows", or "Show less" once open.
        static func foldTitle(total: Int, unit: CardFoldUnit, isOpen: Bool, locale: Locale) -> String {
            guard !isOpen else { return LocalizedStringResource("Show less", bundle: #bundle).string(in: locale) }
            let resource =
                switch unit {
                case .lines: LocalizedStringResource("Show all \(total) lines", bundle: #bundle)
                case .rows: LocalizedStringResource("Show all \(total) rows", bundle: #bundle)
                }
            return resource.string(in: locale)
        }

        /// A row of push buttons in a body, drawn as the buttons of the footer of the card: the
        /// chips of `open`, the options of `ask_choice`. They start at the left of the body, in
        /// their order, and go on to a row under when one does not fit; a disabled button
        /// (`CardFooterButton.isEnabled`) draws grey and takes no click. A click runs the command of
        /// its button, which the element handles. Nothing for no button.
        ///
        ///     let options = choice.options.map {
        ///         CardFooterButton(title: $0.label, command: "card/choice/\($0.id)", style: .secondary)
        ///     }
        ///     let row = CardBody.buttons(options, width: width)
        public static func buttons(_ buttons: [CardFooterButton], width: CGFloat) -> RowLayout {
            CardPushButtons.row(buttons, width: width)
        }
    }
#endif
