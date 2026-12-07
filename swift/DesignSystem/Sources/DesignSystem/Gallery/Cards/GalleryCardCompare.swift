#if os(macOS)
    import SwiftUI

    /// GalleryCardCompare is the compare card of the gallery, which `compare_images` shows: a
    /// sign-in window before and after its button lines up with its fields, then the same card
    /// while one image still comes and the other could not.
    struct GalleryCardCompare: View {
        var body: some View {
            GalleryCardEntry("CompareCard (compare_images)", layout: Self.layout)
            GalleryCardEntry("CompareCard (compare_images), images to come", layout: Self.coming)
        }

        static let header = CardHeader(symbol: .compare, title: "Sign-in button aligned with the fields")
        static let caption = "The button now starts and ends with the fields, 16 px under the password instead of 8."

        /// The card as the conversation draws it, its two images arrived.
        static func layout(width: CGFloat) -> RowLayout {
            let content = CompareCardContent(
                before: .init(label: "main", image: signIn(aligned: false)),
                after: .init(label: "fix/login-button", image: signIn(aligned: true)), caption: caption,
                aspect: CGFloat(imageWidth) / CGFloat(imageHeight))
            return card(content, width: width)
        }

        /// The card while its first image comes and its second could not.
        static func coming(width: CGFloat) -> RowLayout {
            let content = CompareCardContent(
                before: .init(), after: .init(isMissing: true), caption: caption,
                aspect: CGFloat(imageWidth) / CGFloat(imageHeight))
            return card(content, width: width)
        }

        private static func card(_ content: CompareCardContent, width: CGFloat) -> RowLayout {
            ConversationLayouts.card(
                header: header, state: .shown, isOpen: false, isSending: false, buttons: [], actions: [], width: width,
                locale: .current
            ) { ConversationLayouts.compareBody(content, width: $0, locale: .current) }
        }

        private static let imageWidth = 760
        private static let imageHeight = 560

        /// A screenshot of a sign-in window: its title bar, its logo and heading, two fields and its
        /// button, which drifts right and nearly touches the password field unless aligned.
        private static func signIn(aligned: Bool) -> RowImage? {
            let width = CGFloat(imageWidth)
            let height = CGFloat(imageHeight)
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                let context = CGContext(
                    data: nil, width: imageWidth, height: imageHeight, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
            else { return nil }
            // From the top, as the window reads.
            context.translateBy(x: 0, y: height)
            context.scaleBy(x: 1, y: -1)
            let blue = CGColor(srgbRed: 0.18, green: 0.42, blue: 1, alpha: 1)
            func fill(_ rect: CGRect, radius: CGFloat, _ color: CGColor) {
                context.setFillColor(color)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.fillPath()
            }
            fill(CGRect(x: 0, y: 0, width: width, height: height), radius: 0, CGColor(gray: 1, alpha: 1))
            fill(CGRect(x: 0, y: 0, width: width, height: 52), radius: 0, CGColor(gray: 0.95, alpha: 1))
            let lights = [
                CGColor(srgbRed: 1, green: 0.37, blue: 0.34, alpha: 1),
                CGColor(srgbRed: 1, green: 0.74, blue: 0.18, alpha: 1),
                CGColor(srgbRed: 0.16, green: 0.78, blue: 0.25, alpha: 1),
            ]
            for (index, light) in lights.enumerated() {
                fill(CGRect(x: 24 + CGFloat(index) * 30, y: 18, width: 16, height: 16), radius: 8, light)
            }
            let center = width / 2
            fill(CGRect(x: center - 36, y: 86, width: 72, height: 72), radius: 18, blue)
            fill(CGRect(x: center - 120, y: 182, width: 240, height: 26), radius: 6, CGColor(gray: 0.12, alpha: 1))
            let left = center - 210
            for top in [236, 300] as [CGFloat] {
                let field = CGRect(x: left, y: top, width: 420, height: 48)
                fill(field, radius: 10, CGColor(gray: 0.79, alpha: 1))
                fill(field.insetBy(dx: 2, dy: 2), radius: 8, CGColor(gray: 1, alpha: 1))
                fill(CGRect(x: left + 18, y: top + 18, width: 90, height: 12), radius: 6, CGColor(gray: 0.6, alpha: 1))
            }
            let button =
                aligned
                ? CGRect(x: left, y: 380, width: 420, height: 50) : CGRect(x: left + 34, y: 358, width: 384, height: 50)
            fill(button, radius: 10, blue)
            fill(
                CGRect(x: button.midX - 40, y: button.midY - 7, width: 80, height: 14), radius: 7,
                CGColor(gray: 1, alpha: 1))
            fill(CGRect(x: center - 100, y: button.maxY + 26, width: 200, height: 14), radius: 7, blue)
            return context.makeImage().map(RowImage.init)
        }
    }

    #Preview("Light") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardCompare.layout)
            .previewSurface(.light, width: GalleryCardEntry.previewWidth)
    }

    #Preview("Dark") {
        DrawnPreview(width: GalleryCardEntry.width, layout: GalleryCardCompare.layout)
            .previewSurface(.dark, width: GalleryCardEntry.previewWidth)
    }
#endif
