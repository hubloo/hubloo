#if os(macOS)
    import SwiftUI

    /// GalleryCardSummary is the summary card of the gallery, which `complete_session` shows: a
    /// session that compacted its idle conversations, with every fact, two screenshots and what is
    /// left to do, then one that gave its summary alone.
    struct GalleryCardSummary: View {
        var body: some View {
            GalleryCardEntry("SummaryCard (complete_session)", layout: Self.layout)
            GalleryCardEntry("SummaryCard (complete_session), the summary alone", layout: Self.summaryAlone)
        }

        /// The card as the conversation draws it, holding every part.
        static func layout(width: CGFloat) -> RowLayout {
            card(content, width: width)
        }

        /// The card of a call that gave its summary alone, outside a repository.
        static func summaryAlone(width: CGFloat) -> RowLayout {
            card(SummaryCardContent(summary: "Renamed the settings keys and moved them to one file."), width: width)
        }

        /// The session that compacted its idle conversations.
        static var content: SummaryCardContent {
            let link = URL(string: "https://github.com/hubloo/hubloo/pull/431").map {
                SummaryCardContent.Link(label: "#431", url: $0)
            }
            return SummaryCardContent(
                summary: "Idle sessions are compacted before the cache of the model expires, and the conversation "
                    + "marks where it happened.",
                changes: .init(files: 14, added: 186, removed: 41),
                tests: .init(passed: 1284, failed: 2),
                pullRequest: link,
                images: [
                    .init(image: screenshot(width: 640, height: 400), caption: "The mark of a compaction"),
                    .init(image: screenshot(width: 400, height: 400), caption: "Its detail, opened"),
                ],
                followUps: ["Measure the savings in production for a week"])
        }

        private static func card(_ content: SummaryCardContent, width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(symbol: .summary, title: ConversationLayouts.summaryTitle(locale: .current)),
                state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
                locale: .current
            ) { ConversationLayouts.summaryBody(content, width: $0, locale: .current) }
        }

        /// A sample screenshot: a window of grey bars on the surface of the app.
        private static func screenshot(width: Int, height: Int) -> RowImage? {
            guard
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.setFillColor(NativeColor.surfaceSecondary.nsColor.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(NativeColor.strongFill.nsColor.cgColor)
            let bar = CGFloat(height) / 12
            for index in 0..<5 {
                let length = CGFloat(width) * (0.8 - CGFloat(index % 3) * 0.2)
                context.fill(CGRect(x: bar, y: bar * CGFloat(2 * index + 1), width: length, height: bar * 0.6))
            }
            context.setFillColor(NativeColor.accent.nsColor.cgColor)
            context.fill(CGRect(x: bar, y: CGFloat(height) - bar * 2, width: CGFloat(width) / 3, height: bar))
            return context.makeImage().map(RowImage.init)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardSummary.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardSummary.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
