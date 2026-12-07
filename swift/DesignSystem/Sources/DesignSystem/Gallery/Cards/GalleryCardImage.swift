#if os(macOS)
    import AppKit
    import SwiftUI

    /// GalleryCardImage is the image card of the gallery, which `show_image` shows: a gallery of the
    /// three screens of a sign-up on a phone, then a lone screenshot of a settings window. The
    /// screenshots are drawn here, the content of a fictional app in colors of its own.
    struct GalleryCardImage: View {
        var body: some View {
            GalleryCardEntry("ImageCard (show_image)", layout: Self.layout)
        }

        /// The two cards as the conversation draws them, one under the other.
        static func layout(width: CGFloat) -> RowLayout {
            var result = card("The three screens of the sign-up", gallery, width: width)
            let lone = card("The settings window after the change", settings, width: width)
            result.append(lone.offset(down: result.height + Spacing.l))
            result.height += Spacing.l + lone.height
            return result
        }

        /// The three screens of the sign-up, with their captions.
        static var gallery: ImageCardContent {
            let captions = ["Welcome", "Email", "Code"]
            return ImageCardContent(
                images: zip(captions, Screens.phones).map { caption, image in
                    ImageCardContent.Image(
                        caption: caption, name: "\(caption.lowercased()).png", pixelWidth: 780, pixelHeight: 1688,
                        picture: image.map { .ready($0) } ?? .failed)
                })
        }

        /// The settings window, with its caption.
        static var settings: ImageCardContent {
            ImageCardContent(images: [
                ImageCardContent.Image(
                    caption: "Compact idle sessions is on, under General.", name: "settings.png", pixelWidth: 1760,
                    pixelHeight: 1080, picture: Screens.window.map { .ready($0) } ?? .failed)
            ])
        }

        private static func card(_ title: String, _ content: ImageCardContent, width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: CardHeader(
                    symbol: .photo, title: title, tag: ConversationLayouts.imageTag(content, locale: .current)),
                state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width, locale: .current
            ) { ConversationLayouts.imageBody(content, width: $0, locale: .current) }
        }
    }

    /// Screens draws the screenshots of the gallery, at twice their size in points as a Retina
    /// screen takes them.
    private enum Screens {
        static var paper: NSColor { NSColor(srgbRed: 0.97, green: 0.96, blue: 0.95, alpha: 1) }
        static var ink: NSColor { NSColor(srgbRed: 0.11, green: 0.11, blue: 0.10, alpha: 1) }
        static var muted: NSColor { NSColor(srgbRed: 0.42, green: 0.42, blue: 0.39, alpha: 1) }
        static var green: NSColor { NSColor(srgbRed: 0.18, green: 0.49, blue: 0.36, alpha: 1) }
        static var line: NSColor { NSColor(srgbRed: 0.87, green: 0.86, blue: 0.83, alpha: 1) }

        /// The welcome, the email and the code of the sign-up.
        static let phones: [RowImage?] = [
            phone(title: "Welcome to Trailmate", lead: "Plan hikes with your friends.", button: "Get started"),
            phone(title: "What’s your email?", lead: "We send you a code to sign in.", button: "Continue", field: true),
            phone(title: "Enter the code", lead: "We sent it to sam@example.com.", button: "Verify", code: true),
        ]

        /// The General pane of a settings window, its new group outlined.
        static let window: RowImage? = render(width: 880, height: 540) { bounds in
            NSColor(srgbRed: 0.96, green: 0.96, blue: 0.97, alpha: 1).setFill()
            bounds.fill()
            NSColor(srgbRed: 0.89, green: 0.89, blue: 0.90, alpha: 1).setFill()
            CGRect(x: 0, y: 0, width: 220, height: bounds.height).fill()
            for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
                color.setFill()
                NSBezierPath(ovalIn: CGRect(x: 18 + CGFloat(index) * 20, y: 16, width: 12, height: 12)).fill()
            }
            let panes = ["General", "Accounts", "Notifications", "Machines", "Appearance"]
            for (index, pane) in panes.enumerated() {
                let row = CGRect(x: 10, y: 60 + CGFloat(index) * 30, width: 200, height: 28)
                if index == 0 {
                    NSColor.systemBlue.setFill()
                    NSBezierPath(roundedRect: row, xRadius: 7, yRadius: 7).fill()
                }
                text(pane, size: 13, color: index == 0 ? .white : ink, at: CGPoint(x: 22, y: row.minY + 5))
            }
            text("General", size: 17, weight: .bold, color: ink, at: CGPoint(x: 246, y: 22))
            group(["Open the last session at launch", "Default model"], top: 62, outlined: false)
            group(["Compact idle sessions", "Idle after"], top: 172, outlined: true)
            group(["Send crash reports"], top: 282, outlined: false)
        }

        /// A screen of the sign-up: a title, a line of grey text, an email field or the boxes of a
        /// code, and its button at the bottom.
        private static func phone(
            title: String, lead: String, button: String, field: Bool = false, code: Bool = false
        ) -> RowImage? {
            render(width: 390, height: 844) { bounds in
                paper.setFill()
                bounds.fill()
                text("9:41", size: 16, weight: .semibold, color: ink, at: CGPoint(x: 34, y: 16))
                text(title, size: 28, weight: .bold, color: ink, at: CGPoint(x: 28, y: 150))
                text(lead, size: 16, color: muted, at: CGPoint(x: 28, y: 194))
                if field {
                    box(CGRect(x: 28, y: 240, width: 334, height: 52), radius: 14, stroke: green)
                    text("sam@example.com", size: 17, color: ink, at: CGPoint(x: 44, y: 255))
                }
                if code {
                    for (index, digit) in ["4", "8", "2", "", "", ""].enumerated() {
                        let frame = CGRect(x: 28 + CGFloat(index) * 57, y: 240, width: 49, height: 60)
                        box(frame, radius: 12, stroke: index == 3 ? green : line)
                        text(digit, size: 26, weight: .semibold, color: ink, at: CGPoint(x: frame.minX + 17, y: 254))
                    }
                }
                let action = CGRect(x: 28, y: 730, width: 334, height: 54)
                green.setFill()
                NSBezierPath(roundedRect: action, xRadius: 14, yRadius: 14).fill()
                let label = attributed(button, size: 17, weight: .semibold, color: .white)
                label.draw(at: CGPoint(x: action.midX - label.size().width / 2, y: action.minY + 16))
            }
        }

        /// A group of rows of the settings window, each with its switch on, outlined in blue when new.
        private static func group(_ rows: [String], top: CGFloat, outlined: Bool) {
            let frame = CGRect(x: 246, y: top, width: 610, height: CGFloat(rows.count) * 44)
            box(frame, radius: 10, stroke: outlined ? .systemBlue : line, width: outlined ? 2 : 1)
            for (index, row) in rows.enumerated() {
                let rowTop = top + CGFloat(index) * 44
                text(row, size: 13, color: ink, at: CGPoint(x: 260, y: rowTop + 13))
                NSColor.systemGreen.setFill()
                NSBezierPath(
                    roundedRect: CGRect(x: 808, y: rowTop + 12, width: 34, height: 20), xRadius: 10, yRadius: 10
                )
                .fill()
                NSColor.white.setFill()
                NSBezierPath(ovalIn: CGRect(x: 824, y: rowTop + 14, width: 16, height: 16)).fill()
            }
        }

        private static func box(_ frame: CGRect, radius: CGFloat, stroke: NSColor, width: CGFloat = 1.5) {
            let path = NSBezierPath(roundedRect: frame, xRadius: radius, yRadius: radius)
            NSColor.white.setFill()
            path.fill()
            stroke.setStroke()
            path.lineWidth = width
            path.stroke()
        }

        private static func text(
            _ string: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor, at point: CGPoint
        ) {
            attributed(string, size: size, weight: weight, color: color).draw(at: point)
        }

        private static func attributed(
            _ string: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor
        ) -> NSAttributedString {
            NSAttributedString(
                string: string,
                attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
        }

        /// The image of what draw draws in a box of width by height points, top down, at twice its
        /// size.
        private static func render(width: CGFloat, height: CGFloat, draw: (CGRect) -> Void) -> RowImage? {
            let scale: CGFloat = 2
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: nil, width: Int(width * scale), height: Int(height * scale), bitsPerComponent: 8,
                    bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            context.translateBy(x: 0, y: height * scale)
            context.scaleBy(x: scale, y: -scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            draw(CGRect(x: 0, y: 0, width: width, height: height))
            NSGraphicsContext.restoreGraphicsState()
            return context.makeImage().map(RowImage.init)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardImage.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardImage.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
