#if os(macOS)
    import SwiftUI

    /// AnnotationEditor is where the reader marks up the image of an annotation card, in the slot of
    /// its card, as high as `ConversationLayouts.annotationEditorHeight` says: the image, which the
    /// tool picked draws on with a drag (words with a click), then a line with the tools, or the note
    /// of the mark selected, typed at the reading size of the conversation, and the button that
    /// removes it. Its marks are in pixels of the image as it shows, its orientation applied, within
    /// the size its asset gives, which the service measures so. A mark drawn is selected, its note ready
    /// to type; a click on its number, or on words, selects it again. Its marks are drawn as the card
    /// draws them (`AnnotationGeometry`), so the card shows them the same once sent. Every change of
    /// its marks goes to onChange, which the chat keeps with the card, so the marks outlive the view.
    public struct AnnotationEditor: View {
        let pixelSize: CGSize
        let image: (Int) -> RowImage?
        let onChange: @MainActor ([AnnotationMark]) -> Void
        @State private var marks: [AnnotationMark]
        @State private var tool: AnnotationShape = .box
        @State private var selected: Int?
        @State private var drawing: AnnotationMark?
        @FocusState private var isNoteFocused: Bool
        @Environment(\.theme) private var theme
        @Environment(\.locale) private var locale
        @Environment(\.readingSize) private var readingSize

        /// The least a drag travels, in points, before it draws: a shorter one is a click.
        private static var leastDrag: CGFloat { Spacing.xxxs * 2 }

        /// AnnotationEditor marks up an image of pixelSize pixels, holding marks at first; image
        /// gives the image decoded at most the pixels given on its long edge, nil until it arrives.
        public init(
            pixelSize: CGSize, marks: [AnnotationMark], image: @escaping (Int) -> RowImage?,
            onChange: @escaping @MainActor ([AnnotationMark]) -> Void
        ) {
            self.pixelSize = pixelSize
            self.image = image
            self.onChange = onChange
            _marks = State(initialValue: marks)
        }

        public var body: some View {
            GeometryReader { proxy in
                let size = ConversationLayouts.annotationImageSize(pixelSize: pixelSize, width: proxy.size.width)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    canvas(AnnotationGeometry(pixelSize: pixelSize, frame: CGRect(origin: .zero, size: size)))
                    controls
                        .frame(height: ConversationLayouts.annotationControlHeight(readingSize: readingSize))
                }
            }
            .onChange(of: marks) { _, marks in onChange(marks) }
            .onChange(of: tool) { select(nil) }
        }

        // MARK: - The image and its marks

        private func canvas(_ geometry: AnnotationGeometry) -> some View {
            let size = geometry.frame.size
            let lines = marks + (drawing.map { [$0] } ?? [])
            return ZStack(alignment: .topLeading) {
                picture(size)
                Canvas { context, _ in
                    for mark in lines {
                        guard let path = geometry.path(mark) else { continue }
                        context.stroke(
                            Path(path), with: .color(theme.danger),
                            style: StrokeStyle(lineWidth: AnnotationGeometry.lineWidth, lineJoin: .round))
                    }
                }
                .allowsHitTesting(false)
                ForEach(marks.indices, id: \.self) { index in
                    label(index, geometry: geometry)
                }
            }
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipShape(.rect(cornerRadius: Radius.tight))
            .contentShape(.rect)
            .gesture(drag(geometry))
            .accessibilityElement(children: .contain)
            .accessibilityLabel(spokenText)
        }

        @ViewBuilder
        private func picture(_ size: CGSize) -> some View {
            if let image = image(ConversationLayouts.annotationPixelBound(size)) {
                Image(decorative: image.image, scale: 1)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size.width, height: size.height)
            } else {
                Rectangle()
                    .fill(theme.fill)
                    .frame(width: size.width, height: size.height)
            }
        }

        /// The number of the mark at index on the image, or its words: a click selects it.
        @ViewBuilder
        private func label(_ index: Int, geometry: AnnotationGeometry) -> some View {
            let mark = marks[index]
            if let center = geometry.badgeCenter(mark) {
                Button {
                    select(index)
                } label: {
                    AnnotationBadge(number: index + 1, isSelected: selected == index)
                }
                .buttonStyle(.plain)
                .position(center)
                .accessibilityLabel(ConversationLayouts.annotationMarkName(index + 1, locale: locale))
            } else if let placement = geometry.textPlacement(mark) {
                Button {
                    select(index)
                } label: {
                    AnnotationWords(text: mark.trimmedNote, isSelected: selected == index)
                        .frame(
                            maxWidth: placement.wordsWidth + AnnotationGeometry.textPadding.width * 2,
                            alignment: .leading)
                }
                .buttonStyle(.plain)
                .fixedSize(horizontal: false, vertical: true)
                .offset(x: placement.origin.x, y: placement.origin.y)
                .accessibilityLabel(ConversationLayouts.annotationMarkName(index + 1, locale: locale))
            }
        }

        private var spokenText: String {
            guard !marks.isEmpty else { return tool.hint(locale: locale) }
            return ConversationLayouts.annotationSpokenText(
                AnnotationCardContent(pixelSize: pixelSize, marks: marks), locale: locale)
        }

        // MARK: - Drawing

        private func drag(_ geometry: AnnotationGeometry) -> some Gesture {
            DragGesture(minimumDistance: 0)
                .onChanged { value in draw(value, geometry: geometry) }
                .onEnded { value in finish(value, geometry: geometry) }
        }

        /// Draws the mark of the tool as the drag goes, once it travelled past a click.
        private func draw(_ value: DragGesture.Value, geometry: AnnotationGeometry) {
            guard tool != .text, marks.count < AnnotationLimits.marks else { return }
            let here = geometry.pixel(value.location)
            guard var mark = drawing else {
                if hypot(value.translation.width, value.translation.height) >= Self.leastDrag {
                    drawing = AnnotationMark(shape: tool, points: [geometry.pixel(value.startLocation), here])
                }
                return
            }
            switch tool {
            case .box, .arrow:
                mark.points = [mark.points[0], here]
            case .pen:
                // A point a few pixels from the last adds nothing the line shows.
                guard let last = mark.points.last, mark.points.count < AnnotationLimits.penPoints else { return }
                let from = geometry.point(last)
                guard hypot(value.location.x - from.x, value.location.y - from.y) >= Self.leastDrag else { return }
                mark.points.append(here)
            case .text:
                return
            }
            drawing = mark
        }

        /// Keeps the mark the drag drew, or the words a click starts; a click of another tool lets
        /// go of the mark selected.
        private func finish(_ value: DragGesture.Value, geometry: AnnotationGeometry) {
            let drawn = drawing
            drawing = nil
            if tool == .text {
                guard marks.count < AnnotationLimits.marks else { return }
                add(AnnotationMark(shape: .text, points: [geometry.pixel(value.startLocation)]))
                return
            }
            guard let drawn, Self.hasSize(drawn) else {
                select(nil)
                return
            }
            add(drawn)
        }

        /// Whether a mark drawn is one the card takes: a box with an area, an arrow with a length, a
        /// line of two points.
        private static func hasSize(_ mark: AnnotationMark) -> Bool {
            guard mark.points.count >= 2 else { return false }
            let first = mark.points[0]
            let last = mark.points[mark.points.count - 1]
            switch mark.shape {
            case .box: return first.x != last.x && first.y != last.y
            case .arrow: return first != last
            case .pen: return true
            case .text: return false
            }
        }

        private func add(_ mark: AnnotationMark) {
            select(nil)
            marks.append(mark)
            select(marks.count - 1)
        }

        /// Selects the mark at index, nil for none: its note takes the keys. Words left empty are
        /// removed as the reader leaves them, as the card takes no words without any.
        private func select(_ index: Int?) {
            var target = index
            if let current = selected, current != index, marks.indices.contains(current),
                marks[current].shape == .text, marks[current].trimmedNote == nil
            {
                marks.remove(at: current)
                if let shifted = target, shifted > current { target = shifted - 1 }
            }
            selected = target
            isNoteFocused = target != nil
        }

        private func remove(_ index: Int) {
            guard marks.indices.contains(index) else { return }
            selected = nil
            isNoteFocused = false
            marks.remove(at: index)
        }

        // MARK: - The line of the tools

        @ViewBuilder private var controls: some View {
            HStack(spacing: Spacing.s) {
                SegmentedPicker(
                    LocalizedStringResource("Tool", table: "CardAnnotation", bundle: #bundle).string(in: locale),
                    options: AnnotationShape.allCases.map { MenuOption($0, title: $0.title(locale: locale)) },
                    selection: $tool
                )
                .fixedSize()
                if let index = selected, marks.indices.contains(index) {
                    if marks[index].shape != .text {
                        AnnotationBadge(number: index + 1, isSelected: false)
                            .accessibilityHidden(true)
                    }
                    noteField(index)
                    PlainIconButton(
                        .trash,
                        help: LocalizedStringResource("Remove the mark", table: "CardAnnotation", bundle: #bundle)
                            .string(in: locale), size: .small
                    ) { remove(index) }
                } else {
                    Text(verbatim: tool.hint(locale: locale))
                        .textStyle(.subtitle)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }
            }
        }

        private func noteField(_ index: Int) -> some View {
            let placeholder =
                marks[index].shape == .text
                ? LocalizedStringResource("Words to write", table: "CardAnnotation", bundle: #bundle)
                : LocalizedStringResource("Note on this mark", table: "CardAnnotation", bundle: #bundle)
            let note = Binding<String>(
                get: { marks.indices.contains(index) ? marks[index].note : "" },
                set: { text in
                    guard marks.indices.contains(index) else { return }
                    marks[index].note = String(text.prefix(AnnotationLimits.note))
                })
            return TextField(placeholder.string(in: locale), text: note)
                .textFieldStyle(.plain)
                .readingStyle(.text)
                .focused($isNoteFocused)
                .onSubmit { isNoteFocused = false }
                .padding(.vertical, Spacing.xxs)
                .padding(.horizontal, Spacing.s)
                .background(theme.surface, in: .rect(cornerRadius: Radius.tight))
        }
    }

    /// AnnotationBadge is the number of a mark in its red disc, as the card draws it; a ring around
    /// it says the mark is selected.
    private struct AnnotationBadge: View {
        let number: Int
        let isSelected: Bool
        @Environment(\.theme) private var theme

        var body: some View {
            let side = AnnotationGeometry.badgeSide
            Text(verbatim: number.formatted(.number.grouping(.never)))
                .textStyle(.subtitle, tone: .onAccent, weight: .semibold)
                .frame(width: side, height: side)
                .background(theme.dangerFill, in: .circle)
                .padding(Spacing.xxxs)
                .overlay {
                    if isSelected {
                        Circle().strokeBorder(theme.danger, lineWidth: Spacing.hairline)
                    }
                }
                .contentShape(.circle)
        }
    }

    /// AnnotationWords are the words of a text mark on their red label, as the card draws them; a
    /// label still empty keeps the room of a letter, so the reader sees where the words go.
    private struct AnnotationWords: View {
        let text: String?
        let isSelected: Bool
        @Environment(\.theme) private var theme

        var body: some View {
            let padding = AnnotationGeometry.textPadding
            Text(verbatim: text ?? " ")
                .textStyle(.text, tone: .onAccent)
                .lineLimit(AnnotationGeometry.textLines)
                .multilineTextAlignment(.leading)
                .padding(.vertical, padding.height)
                .padding(.horizontal, padding.width)
                .background(theme.dangerFill, in: .rect(cornerRadius: Radius.tight))
                .overlay {
                    if isSelected {
                        RoundedRectangle(cornerRadius: Radius.tight)
                            .stroke(theme.danger, lineWidth: Spacing.hairline)
                            .padding(-Spacing.xxxs)
                    }
                }
                .contentShape(.rect)
        }
    }
#endif
