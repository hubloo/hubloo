#if os(macOS)
    import AppKit
    import SwiftUI

    /// GalleryCardAnnotation is the annotation card of the gallery, which `annotate_image` shows: a
    /// screenshot of a dashboard waiting for the marks of the user, the editor the reader draws them
    /// in, and the card answered, opened on the marks and their notes.
    struct GalleryCardAnnotation: View {
        var body: some View {
            GalleryCardEntry("AnnotationCard (annotate_image)", layout: Self.layout)
            GalleryItem("AnnotationEditor (annotate_image)") { Self.editor }
            GalleryCardEntry("AnnotationCard (annotate_image), answered and opened", layout: Self.answered)
        }

        /// The size of the screenshot, in pixels.
        nonisolated static let pixelSize = CGSize(width: 1200, height: 750)

        static let header = CardHeader(symbol: .annotation, title: "Circle what looks wrong on the dashboard")

        /// The marks of the user: a box, an arrow, a line drawn by hand and words.
        static let marks = [
            AnnotationMark(
                shape: .box, points: [CGPoint(x: 612, y: 100), CGPoint(x: 1176, y: 340)],
                note: "The number of subscribers overflows its card"),
            AnnotationMark(
                shape: .arrow, points: [CGPoint(x: 760, y: 712), CGPoint(x: 990, y: 664)],
                note: "The button touches the edge"),
            AnnotationMark(
                shape: .pen,
                points: [
                    CGPoint(x: 70, y: 548), CGPoint(x: 120, y: 556), CGPoint(x: 170, y: 546), CGPoint(x: 220, y: 557),
                    CGPoint(x: 270, y: 547),
                ], note: "Too pale to read"),
            AnnotationMark(shape: .text, points: [CGPoint(x: 360, y: 440)], note: "Same grey as the labels?"),
        ]

        /// The card waiting for marks, as the conversation draws it before the reader opens its
        /// editor.
        static func layout(width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: header, state: .waiting(decline: .cancel(locale: .current)), isOpen: false, isSending: false,
                buttons: ConversationLayouts.annotationButtons(hasMarks: false, locale: .current), actions: [],
                width: width, locale: .current
            ) { width in
                ConversationLayouts.annotationBody(
                    AnnotationCardContent(pixelSize: pixelSize, image: dashboard, invitesMarks: true), width: width,
                    locale: .current)
            }
        }

        /// The card answered, opened on its marks and their notes.
        static func answered(width: CGFloat) -> RowLayout {
            let summary = ConversationLayouts.annotationSummary(markCount: marks.count, locale: .current)
            return ConversationLayouts.card(
                header: header, state: .answered(summary: summary, time: "14:02"), isOpen: true, isSending: false,
                buttons: [], actions: [], width: width, locale: .current
            ) { width in
                ConversationLayouts.annotationBody(
                    AnnotationCardContent(pixelSize: pixelSize, image: dashboard, marks: marks), width: width,
                    locale: .current)
            }
        }

        /// The editor, as the slot of the card holds it, with the marks drawn so far.
        static var editor: some View {
            let width = ConversationLayouts.cardBodyWidth(GalleryCardEntry.width)
            return AnnotationEditor(pixelSize: pixelSize, marks: marks, image: { _ in dashboard }, onChange: { _ in })
                .frame(
                    width: width,
                    height: ConversationLayouts.annotationEditorHeight(
                        pixelSize: pixelSize, width: width, readingSize: .medium))
        }

        /// A screenshot of a dashboard whose subscribers overflow their card, whose churn is too pale
        /// and whose button touches the edge.
        nonisolated static let dashboard: RowImage? = drawDashboard()

        nonisolated private static func drawDashboard() -> RowImage? {
            let width = Int(pixelSize.width)
            let height = Int(pixelSize.height)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            // Drawn top down, as a screen reads.
            context.translateBy(x: 0, y: CGFloat(height))
            context.scaleBy(x: 1, y: -1)
            let previous = NSGraphicsContext.current
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            defer { NSGraphicsContext.current = previous }

            func fill(_ rect: CGRect, _ color: NSColor, radius: CGFloat = 0) {
                color.setFill()
                NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            }
            func write(_ text: String, at point: CGPoint, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
                NSAttributedString(
                    string: text,
                    attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color]
                ).draw(at: point)
            }
            let ink = NSColor(srgbRed: 0.11, green: 0.12, blue: 0.14, alpha: 1)
            let label = NSColor(srgbRed: 0.45, green: 0.47, blue: 0.51, alpha: 1)
            let pale = NSColor(srgbRed: 0.78, green: 0.79, blue: 0.81, alpha: 1)
            let card = NSColor.white
            fill(
                CGRect(x: 0, y: 0, width: width, height: height),
                NSColor(srgbRed: 0.95, green: 0.96, blue: 0.97, alpha: 1))
            fill(CGRect(x: 0, y: 0, width: width, height: 72), card)
            write("Dashboard", at: CGPoint(x: 40, y: 18), size: 28, weight: .bold, color: ink)
            write("December", at: CGPoint(x: 1040, y: 24), size: 22, weight: .regular, color: label)
            func tile(_ rect: CGRect, _ title: String, _ value: String, color: NSColor) {
                fill(rect, card, radius: 18)
                write(title, at: CGPoint(x: rect.minX + 32, y: rect.minY + 32), size: 24, weight: .medium, color: label)
                write(value, at: CGPoint(x: rect.minX + 32, y: rect.minY + 96), size: 60, weight: .bold, color: color)
            }
            tile(CGRect(x: 40, y: 112, width: 540, height: 216), "Revenue", "12,480 €", color: ink)
            tile(CGRect(x: 620, y: 112, width: 540, height: 216), "Subscribers", "1,204,312 active people", color: ink)
            tile(CGRect(x: 40, y: 368, width: 540, height: 216), "Churn", "2.1 %", color: pale)
            tile(CGRect(x: 620, y: 368, width: 540, height: 216), "MRR", "4,200 €", color: ink)
            fill(
                CGRect(x: 1000, y: 628, width: 200, height: 72),
                NSColor(srgbRed: 0.0, green: 0.44, blue: 0.89, alpha: 1), radius: 14)
            write("Export", at: CGPoint(x: 1052, y: 646), size: 28, weight: .semibold, color: .white)
            return context.makeImage().map(RowImage.init)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardAnnotation.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardAnnotation.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Editor, light") {
        GalleryCardAnnotation.editor
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Editor, dark") {
        GalleryCardAnnotation.editor
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Answered, dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardAnnotation.answered)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
