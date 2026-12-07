#if os(macOS)
    import CoreText
    import SwiftUI

    /// GalleryCardFilePreview is the file preview card of the gallery, which `preview_file` shows: a
    /// page of the release notes of a version and a font, each made here rather than carried as a
    /// file.
    struct GalleryCardFilePreview: View {
        var body: some View {
            GalleryCardEntry("FilePreviewCard (preview_file), a PDF", layout: Self.layout)
            GalleryCardEntry("FilePreviewCard (preview_file), a font", layout: Self.font)
        }

        /// The second page of the release notes, as the conversation draws it.
        static func layout(width: CGFloat) -> RowLayout {
            let file = FilePreviewFile(data: releaseNotes, kind: .pdf).map { FilePreviewCardContent.File.ready($0) }
            let content = FilePreviewCardContent(
                kind: .pdf, path: "docs/release-notes-1.8.2.pdf", page: 2, file: file ?? .missing)
            return card("Release notes, v1.8.2", content: content, width: width)
        }

        /// A font of the Mac, as a font the agent made would show.
        static func font(width: CGFloat) -> RowLayout {
            let source = CTFontCreateWithName("Georgia" as CFString, 0, nil)
            let url = CTFontCopyAttribute(source, kCTFontURLAttribute) as? URL
            let data = url.flatMap { try? Data(contentsOf: $0) }
            let file = data.flatMap { FilePreviewFile(data: $0, kind: .font) }.map {
                FilePreviewCardContent.File.ready($0)
            }
            let content = FilePreviewCardContent(kind: .font, file: file ?? .missing)
            return card("fonts/Georgia.ttf", content: content, width: width)
        }

        private static func card(_ title: String, content: FilePreviewCardContent, width: CGFloat) -> RowLayout {
            let header = CardHeader(
                symbol: .filePreview, title: title, tag: ConversationLayouts.filePreviewTag(content, locale: .current),
                trailing: ConversationLayouts.filePreviewButtons(content, locale: .current))
            return ConversationLayouts.card(
                header: header, state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
                locale: .current
            ) { ConversationLayouts.filePreviewBody(content, width: $0, locale: .current) }
        }

        /// The release notes of a version: three US Letter pages of headings and paragraphs.
        static let releaseNotes: Data = {
            // Lines of 16 points and more are headings, set in bold.
            let pages: [[(String, CGFloat)]] = [
                [
                    ("Hubloo 1.8.2", 28), ("Release notes", 14),
                    ("This release fixes the compaction of idle sessions and speeds up the sidebar.", 11),
                ],
                [
                    ("What changed", 20),
                    ("Idle sessions compact after ten minutes, never while a tool runs.", 11),
                    ("The sidebar draws three thousand sessions without a hitch.", 11),
                    ("Cards show a preview of PDFs and fonts.", 11),
                    ("Fixed", 16),
                    ("A migration no longer runs twice after a crash.", 11),
                    ("The composer keeps its draft when a chat closes.", 11),
                ],
                [("Thanks", 20), ("To everyone who reported a bug.", 11)],
            ]
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                let context = CGContext(consumer: consumer, mediaBox: &box, nil)
            else { return Data() }
            for lines in pages {
                context.beginPDFPage(nil)
                var top: CGFloat = 72
                for (text, size) in lines {
                    let font = CTFontCreateUIFontForLanguage(size >= 16 ? .emphasizedSystem : .system, size, nil)
                    let attributes: [NSAttributedString.Key: Any] = [.font: font as Any]
                    let line = CTLineCreateWithAttributedString(
                        NSAttributedString(string: text, attributes: attributes))
                    top += size * 1.6
                    context.textPosition = CGPoint(x: 72, y: box.height - top)
                    CTLineDraw(line, context)
                }
                // A chart of the release under the text: four grey bars.
                for (index, height) in [80.0, 140, 110, 180].enumerated() {
                    context.setFillColor(CGColor(gray: 0.55, alpha: 1))
                    context.fill(CGRect(x: 72 + CGFloat(index) * 60, y: 160, width: 40, height: height))
                }
                context.endPDFPage()
            }
            context.closePDF()
            return data as Data
        }()
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardFilePreview.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardFilePreview.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
