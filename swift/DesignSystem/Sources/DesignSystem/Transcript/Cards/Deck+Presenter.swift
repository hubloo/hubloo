#if os(macOS)
    import AppKit
    import SwiftUI

    /// DeckPresenter presents a deck in a window of its own: the slide as large as the window holds
    /// it, on the surface of the window, then a line of controls, the notes of the slide above it on
    /// demand. The arrows, the space bar and the keys of a remote step through the slides; Escape
    /// closes it. It draws the images its `DeckPresentedImages` holds, those of the slide shown and
    /// of its neighbours, and has it follow each step.
    public struct DeckPresenter: View {
        let images: DeckPresentedImages
        let show: (Int) -> Void
        let close: () -> Void
        @State private var shown: Int
        @State private var showsNotes = false
        @FocusState private var hasFocus: Bool
        @Environment(\.theme) private var theme
        @Environment(\.colorScheme) private var colorScheme
        @Environment(\.displayScale) private var displayScale
        @Environment(\.locale) private var locale

        /// The presenter of the deck of images, from its slide shown; show is told each slide it
        /// steps to, so the card in the conversation follows it, and close closes its window.
        public init(
            _ images: DeckPresentedImages, show: @escaping (Int) -> Void = { _ in }, close: @escaping () -> Void
        ) {
            self.images = images
            self.show = show
            self.close = close
            _shown = State(initialValue: images.content.shown)
        }

        private var content: DeckCardContent { images.content }

        public var body: some View {
            VStack(spacing: 0) {
                GeometryReader { proxy in
                    slide(fitting: proxy.size)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                }
                if showsNotes, let notes = slideShown?.notes {
                    ScrollView {
                        Text(verbatim: notes)
                            .textStyle(.text, tone: .secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: Size.foldedCode)
                    .padding(.horizontal, Spacing.xl)
                }
                controls
            }
            .background(theme.surface)
            .focusable()
            .focused($hasFocus)
            .focusEffectDisabled()
            .onAppear {
                hasFocus = true
                images.show(shown)
            }
            .onKeyPress(keys: [.leftArrow, .upArrow, .pageUp]) { _ in
                step(-1)
                return .handled
            }
            .onKeyPress(keys: [.rightArrow, .downArrow, .pageDown, .space]) { _ in
                step(1)
                return .handled
            }
            .onKeyPress(.escape) {
                close()
                return .handled
            }
        }

        private var slideShown: DeckCardContent.Slide? {
            images.slide(shown)
        }

        /// The slide shown, drawn as large as it fits size, sharp at the scale of the screen.
        @ViewBuilder
        private func slide(fitting size: CGSize) -> some View {
            if let slide = slideShown {
                let canvas = ConversationLayouts.deckCanvas(slide, index: shown, locale: locale)
                let scale = min(size.width / canvas.width, size.height / canvas.height)
                if scale > 0, scale.isFinite,
                    let appearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua),
                    let image = RowSnapshot.image(
                        of: canvas, appearance: appearance, scale: scale * displayScale, background: .surface)
                {
                    Image(decorative: image, scale: displayScale)
                        .frame(width: canvas.width * scale, height: canvas.height * scale)
                        .accessibilityElement()
                        .accessibilityLabel(Text(verbatim: canvas.spokenText))
                }
            }
        }

        /// The line under the slide: the slide before, which slide shows, the slide after, then the
        /// notes, when the deck has some, and the close button.
        private var controls: some View {
            let deck = DeckCardContent(slides: content.slides, shown: shown)
            return HStack(spacing: Spacing.xs) {
                PlainIconButton(.chevronLeft, help: DeckWords.previous.string(in: locale)) { step(-1) }
                if let tag = ConversationLayouts.deckTag(deck, locale: locale) {
                    Text(verbatim: tag).textStyle(.subtitle, tone: .secondary).monospacedDigit()
                }
                PlainIconButton(.chevronRight, help: DeckWords.next.string(in: locale)) { step(1) }
                Spacer()
                if content.hasNotes {
                    PlainIconButton(
                        .fileText, help: (showsNotes ? DeckWords.hideNotes : DeckWords.showNotes).string(in: locale)
                    ) { showsNotes.toggle() }
                }
                PlainIconButton(.close, help: DeckWords.close.string(in: locale), action: close)
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.s)
        }

        private func step(_ offset: Int) {
            let next = min(max(shown + offset, 0), max(content.slides.count - 1, 0))
            guard next != shown else { return }
            shown = next
            images.show(next)
            show(next)
        }
    }
#endif
