#if os(macOS)
    import SwiftUI

    /// FormCardView is the body of a form card SwiftUI hosts while the card waits: the fields the
    /// user edits, each standing on its piece of the poster `ConversationLayouts.formBody` draws,
    /// on the grey of the card, which hides the poster. It shows the values of content, and tells
    /// onChange each change, with the id of the field and its kind holding the new value; the chat
    /// keeps them, and the card sends what it keeps. Return in a field of one line tells onSubmit,
    /// which sends the form as a sheet of the Mac sends on Return; a field of several lines keeps
    /// Return for its lines.
    public struct FormCardView: View {
        let content: FormCardContent
        let onChange: @MainActor (String, FormFieldKind) -> Void
        let onSubmit: @MainActor () -> Void
        /// The values the user gave, ahead of the content the chat makes of them.
        @State private var edits: [String: FormFieldKind] = [:]
        @Environment(\.readingSize) private var readingSize
        @Environment(\.locale) private var locale
        @Environment(\.theme) private var theme

        /// FormCardView edits the fields of content, telling onChange each new value and onSubmit
        /// each Return in a field of one line.
        public init(
            _ content: FormCardContent, onChange: @escaping @MainActor (String, FormFieldKind) -> Void,
            onSubmit: @escaping @MainActor () -> Void = {}
        ) {
            self.content = content
            self.onChange = onChange
            self.onSubmit = onSubmit
        }

        public var body: some View {
            GeometryReader { proxy in
                let geometry = FormGeometry(content, width: proxy.size.width, readingSize: readingSize, locale: locale)
                ZStack(alignment: .topLeading) {
                    ForEach(geometry.rows, id: \.field.id) { row in
                        FormRowView(row: row, kind: kind(of: row.field), onSubmit: onSubmit)
                    }
                }
                .frame(width: proxy.size.width, height: geometry.height, alignment: .topLeading)
            }
            .background(theme.surfaceSecondary)
        }

        /// The value of field, as the user last left it.
        private func kind(of field: FormCardContent.Field) -> Binding<FormFieldKind> {
            Binding(
                get: { edits[field.id] ?? field.kind },
                set: { kind in
                    edits[field.id] = kind
                    onChange(field.id, kind)
                })
        }
    }

    /// FormRowView is one field of a form: its label, its control and its note, each at its frame.
    private struct FormRowView: View {
        let row: FormRow
        @Binding var kind: FormFieldKind
        let onSubmit: @MainActor () -> Void

        var body: some View {
            ZStack(alignment: .topLeading) {
                Text(verbatim: row.field.label)
                    .readingStyle(.text, tone: .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: row.labelWidth, alignment: .leading)
                    .offset(x: row.labelOrigin.x, y: row.labelOrigin.y)
                    .accessibilityHidden(true)
                FormControlView(row: row, kind: $kind, onSubmit: onSubmit)
                    .frame(width: row.control.width, height: row.control.height, alignment: .leading)
                    .offset(x: row.control.minX, y: row.control.minY)
                if let note = row.note {
                    Text(verbatim: note.text.string)
                        .textStyle(.subtitle, tone: row.field.problem == nil ? .secondary : .danger)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: row.noteWidth, alignment: .leading)
                        .offset(x: row.noteOrigin.x, y: row.noteOrigin.y)
                        .accessibilityHidden(true)
                }
            }
        }
    }

    /// FormControlView is the control of a field of a form, which edits its value.
    private struct FormControlView: View {
        let row: FormRow
        @Binding var kind: FormFieldKind
        let onSubmit: @MainActor () -> Void
        @State private var isPresented = false
        @Environment(\.locale) private var locale
        @Environment(\.theme) private var theme

        var body: some View {
            control
                .accessibilityLabel(Text(verbatim: row.field.label))
                .accessibilityHint(Text(verbatim: row.field.spokenNote(locale: locale) ?? ""))
        }

        @ViewBuilder private var control: some View {
            switch kind {
            case .text(let text, let placeholder, let multiline):
                field(
                    Binding(
                        get: { text }, set: { kind = .text($0, placeholder: placeholder, multiline: multiline) }),
                    placeholder: placeholder, lines: multiline ? FormGeometry.textLines : 1)
            case .number(let text, let min, let max, let isWhole):
                field(
                    Binding(get: { text }, set: { kind = .number($0, min: min, max: max, isWhole: isWhole) }),
                    placeholder: nil, lines: 1)
            case .choice(let selected, let options):
                if case .segments = row.style {
                    segments(selected, options: options)
                } else {
                    menu(selected, options: options)
                }
            case .toggle(let isOn):
                SettingsToggle(row.field.label, isOn: Binding(get: { isOn }, set: { kind = .toggle($0) }))
            }
        }

        /// A field of text on the card color, lines high.
        private func field(_ text: Binding<String>, placeholder: String?, lines: Int) -> some View {
            TextField(
                text: text, prompt: placeholder.map { Text(verbatim: $0) }, axis: lines > 1 ? .vertical : .horizontal
            ) { Text(verbatim: row.field.label) }
            .textFieldStyle(.plain)
            .readingStyle(.text)
            .lineLimit(lines, reservesSpace: lines > 1)
            .padding(.vertical, Spacing.xxs)
            .padding(.horizontal, Spacing.s)
            .frame(width: row.control.width, height: row.control.height, alignment: .topLeading)
            .background(theme.surface, in: .rect(cornerRadius: Radius.tight))
            .onSubmit { if lines == 1 { onSubmit() } }
        }

        /// A segment per option on a track of card color, the chosen one raised, as the poster
        /// draws them.
        private func segments(_ selected: String?, options: [String]) -> some View {
            let frames = row.segments(count: options.count)
            return HStack(spacing: 0) {
                ForEach(options.indices, id: \.self) { index in
                    let option = options[index]
                    let frame = frames[index]
                    let isSelected = option == selected
                    Button {
                        withAnimation(Motion.quick) { kind = .choice(option, options: options) }
                    } label: {
                        Text(verbatim: option)
                            .textStyle(
                                .subtitle, tone: isSelected ? .primary : .secondary,
                                weight: isSelected ? .medium : nil
                            )
                            .lineLimit(1)
                            .frame(width: frame.width, height: frame.height)
                            .background(
                                isSelected ? theme.surfaceSecondary : .clear, in: .rect(cornerRadius: Radius.tight)
                            )
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(Spacing.xxxs)
            .background(theme.surface, in: .rect(cornerRadius: Radius.small))
            .accessibilityElement(children: .contain)
        }

        /// A popup of the options: the option chosen, or a grey "Choose…", opening a menu of them.
        private func menu(_ selected: String?, options: [String]) -> some View {
            Button {
                isPresented.toggle()
            } label: {
                FieldFace(text: selected ?? FormFonts.choose(locale: locale), isGrey: selected == nil)
            }
            .buttonStyle(.plain)
            .accessibilityValue(Text(verbatim: selected ?? ""))
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                OptionMenu(
                    options: options.map { MenuOption(Optional($0), title: $0) }, selection: selected
                ) { option in
                    kind = .choice(option, options: options)
                    isPresented = false
                }
            }
        }
    }
#endif
