#if os(macOS)
    import AppKit

    /// FormGeometry is where every piece of a form card stands at a width and a reading size: the
    /// poster the conversation draws (`ConversationLayouts.formBody`) and the view SwiftUI hosts
    /// over it (`FormCardView`) both read it, so the view lands on its poster, and the slot of the
    /// view is as high as both. Each field is a row: its label in a grey column as wide as the
    /// widest, its control after it, and its hint, or what keeps it from being sent, under the
    /// control.
    struct FormGeometry {
        /// The share of the width the labels take at most, before they wrap.
        static let labelShare: CGFloat = 0.4
        /// The lines a text on several lines shows.
        static let textLines = 3
        /// The most options a choice shows as segments: more open a popup.
        static let maximumSegments = 4

        let rows: [FormRow]
        let height: CGFloat

        init(_ content: FormCardContent, width: CGFloat, readingSize: ReadingSize, locale: Locale) {
            let fonts = FormFonts(readingSize: readingSize)
            let natural = content.fields.map { fonts.naturalWidth(fonts.label($0.label)) }
            let column = min(natural.max() ?? 0, max(width * Self.labelShare, 1))
            let columns = FormColumns(label: column, control: column + Spacing.m, width: width)
            var rows: [FormRow] = []
            var top: CGFloat = 0
            for field in content.fields {
                if !rows.isEmpty { top += Spacing.s }
                let row = FormRow(field, top: top, columns: columns, fonts: fonts, locale: locale)
                rows.append(row)
                top = row.bottom
            }
            self.rows = rows
            height = top
        }
    }

    /// FormColumns are the two columns of a form: the labels, and the controls after them.
    struct FormColumns {
        /// The width of the column of the labels.
        let label: CGFloat
        /// Where the controls start.
        let control: CGFloat
        /// The width of the body.
        let width: CGFloat

        /// The width the controls take at most, and their notes.
        var room: CGFloat { max(width - control, 1) }
    }

    /// FormControlStyle is how a field of a form takes its value.
    enum FormControlStyle: Equatable {
        /// A field of text, lines high.
        case field(lines: Int)
        /// A segment per option side by side, each segmentWidth wide.
        case segments(segmentWidth: CGFloat)
        /// A popup of the options.
        case menu
        /// A switch.
        case toggle
    }

    /// FormRow is where the pieces of one field of a form stand, from the top left corner of the
    /// body.
    struct FormRow {
        let field: FormCardContent.Field
        let label: TextBlock
        let labelOrigin: CGPoint
        /// The width of the column of the labels.
        let labelWidth: CGFloat
        let control: CGRect
        let style: FormControlStyle
        /// The grey line of the field, "Required" and its hint, or what keeps it from being sent in
        /// red in its stead.
        let note: TextBlock?
        let noteOrigin: CGPoint
        /// The width the note wraps at.
        let noteWidth: CGFloat
        /// Where the row ends.
        let bottom: CGFloat

        init(_ field: FormCardContent.Field, top: CGFloat, columns: FormColumns, fonts: FormFonts, locale: Locale) {
            self.field = field
            labelWidth = columns.label
            label = TextBlock(fonts.label(field.label), width: max(columns.label, 1), selectable: false)
            let (style, size) = Self.control(field.kind, room: columns.room, fonts: fonts, locale: locale)
            self.style = style
            // The label sits level with the first line of its control.
            let center: CGFloat =
                switch style {
                case .field: Spacing.xxs + fonts.textLine / 2
                case .segments, .menu, .toggle: size.height / 2
                }
            let labelTop = top + center - fonts.textLine / 2
            let lift = max(top - labelTop, 0)
            labelOrigin = CGPoint(x: 0, y: labelTop + lift)
            control = CGRect(x: columns.control, y: top + lift, width: size.width, height: size.height)
            noteWidth = columns.room
            if let text = field.note(locale: locale) {
                let block = TextBlock(
                    fonts.note(text, isProblem: field.problem != nil), width: columns.room, selectable: false)
                note = block
                noteOrigin = CGPoint(x: columns.control, y: control.maxY + Spacing.xxxs)
                bottom = max(labelOrigin.y + label.size.height, noteOrigin.y + block.size.height)
            } else {
                note = nil
                noteOrigin = .zero
                bottom = max(labelOrigin.y + label.size.height, control.maxY)
            }
        }

        /// The style and the size of the control of a field of kind, within room.
        private static func control(
            _ kind: FormFieldKind, room: CGFloat, fonts: FormFonts, locale: Locale
        ) -> (FormControlStyle, CGSize) {
            switch kind {
            case .text(_, _, let multiline):
                let lines = multiline ? FormGeometry.textLines : 1
                return (.field(lines: lines), CGSize(width: room, height: fonts.fieldHeight(lines: lines)))
            case .number:
                return (
                    .field(lines: 1), CGSize(width: min(room, Size.shortField), height: fonts.fieldHeight(lines: 1))
                )
            case .toggle:
                return (.toggle, CGSize(width: FormFonts.switchSize.width, height: Size.smallControl))
            case .choice(_, let options):
                let segment = (options.map { fonts.segmentWidth($0) }.max() ?? 0) + Spacing.sm * 2
                let track = segment * CGFloat(options.count) + Spacing.xxxs * 2
                if options.count <= FormGeometry.maximumSegments, track <= room {
                    return (.segments(segmentWidth: segment), CGSize(width: track, height: fonts.segmentsHeight))
                }
                let widest = (options + [FormFonts.choose(locale: locale)]).map { fonts.menuWidth($0) }.max() ?? 0
                return (.menu, CGSize(width: min(room, widest), height: fonts.menuHeight))
            }
        }

        /// The frames of the segments of a choice, in the order of its options; none for another
        /// control.
        func segments(count: Int) -> [CGRect] {
            guard case .segments(let segmentWidth) = style else { return [] }
            return (0..<count).map { index in
                CGRect(
                    x: control.minX + Spacing.xxxs + segmentWidth * CGFloat(index), y: control.minY + Spacing.xxxs,
                    width: segmentWidth, height: control.height - Spacing.xxxs * 2)
            }
        }

        /// What VoiceOver reads of the field: its label, its value, then what keeps it from being
        /// sent, or whether it is required and its hint.
        func spokenText(locale: Locale) -> String {
            AccessibilityText.sentence([
                field.label, field.kind.shown(locale: locale), field.spokenNote(locale: locale),
            ])
        }
    }

    /// FormFonts are the fonts of a form at a reading size, and the heights of its controls: its
    /// labels and its texts follow the reading size, as the messages do; its notes, its segments
    /// and its popups keep the styles of the controls of the settings.
    struct FormFonts {
        /// The track of the switch of a toggle, as the small switch of the system draws it.
        static var switchSize: CGSize {
            CGSize(width: Size.smallControl + Spacing.sm + Spacing.xxxs, height: Size.smallControl - Spacing.xxxs)
        }

        let textFont: NSFont
        let segmentFont: NSFont
        let menuFont: NSFont
        let noteFont: NSFont

        init(readingSize: ReadingSize) {
            textFont = NativeFont.reading(.text, at: readingSize)
            segmentFont = NativeFont.style(.subtitle, weight: .medium)
            menuFont = NativeFont.style(.heading, weight: .regular)
            noteFont = NativeFont.style(.subtitle)
        }

        /// The height of a line of a label or of the text of a field.
        var textLine: CGFloat { Self.line(textFont) }

        /// The height of a field of text, lines high.
        func fieldHeight(lines: Int) -> CGFloat {
            textLine * CGFloat(lines) + Spacing.xxs * 2
        }

        /// The height of the track of segments.
        var segmentsHeight: CGFloat { Self.line(segmentFont) + (Spacing.inset + Spacing.xxxs) * 2 }

        /// The height of a popup.
        var menuHeight: CGFloat { Self.line(menuFont) + Spacing.xxs * 2 }

        /// The width a segment gives its option, its padding left out.
        func segmentWidth(_ option: String) -> CGFloat {
            naturalWidth(attributed(option, font: segmentFont, color: .textPrimary))
        }

        /// The width of a popup showing option: its text, the chevron after it and its padding.
        func menuWidth(_ option: String) -> CGFloat {
            naturalWidth(attributed(option, font: menuFont, color: .textPrimary)) + Spacing.xs
                + IconSize.small.points + Spacing.sm * 2
        }

        /// The width a text takes on one line.
        func naturalWidth(_ text: NSAttributedString) -> CGFloat {
            TextBlock(text, width: .greatestFiniteMagnitude, selectable: false).usedWidth
        }

        func label(_ string: String) -> NSAttributedString {
            attributed(string, font: textFont, color: .textSecondary)
        }

        func value(_ string: String, isPlaceholder: Bool) -> NSAttributedString {
            attributed(string, font: textFont, color: isPlaceholder ? .textSecondary : .textPrimary)
        }

        func note(_ string: String, isProblem: Bool) -> NSAttributedString {
            attributed(string, font: noteFont, color: isProblem ? NativeColor(TextTone.danger) : .textSecondary)
        }

        func attributed(_ string: String, font: NSFont, color: NativeColor) -> NSAttributedString {
            NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color.nsColor])
        }

        /// "Choose…", which a popup shows while no option is chosen.
        static func choose(locale: Locale) -> String {
            LocalizedStringResource("Choose…", table: "CardForm", bundle: #bundle).string(in: locale)
        }

        /// The height of a line of font, as TextKit lays it out.
        static func line(_ font: NSFont) -> CGFloat {
            ceil(font.ascender - font.descender + font.leading)
        }
    }
#endif
