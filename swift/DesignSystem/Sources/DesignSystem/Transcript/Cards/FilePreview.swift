import Foundation

#if os(macOS)
    import AppKit
    import CoreText
    import Synchronization

    /// FilePreviewKind is the kind of file a file preview card shows, which tells how its thumbnail
    /// is made.
    public enum FilePreviewKind: Sendable, Hashable, CaseIterable {
        /// A PDF: one of its pages, on white, as the sheet of paper it prints on.
        case pdf
        /// A font: a sample of text set in it.
        case font
    }

    /// FilePreviewCardContent is what a file preview card shows: a thumbnail of a file the user does
    /// not read as text, which a click opens in Quick Look, and the path of the file under it.
    public struct FilePreviewCardContent: Sendable, Hashable {
        /// File is where the copy of the file the card shows stands.
        public enum File: Sendable, Hashable {
            /// The copy is on its way: the card keeps the room of a thumbnail.
            case loading
            /// The copy never came, or it is not a file of its kind: the card says it has no preview.
            case missing
            /// The copy, read.
            case ready(FilePreviewFile)
        }

        /// The kind of the file.
        public var kind: FilePreviewKind
        /// The path of the file, relative to the worksite, written under the thumbnail; nil when the
        /// title of the card says it already.
        public var path: String?
        /// The page of a PDF the thumbnail shows, from 1: one past the last shows the last.
        public var page: Int
        /// The copy of the file.
        public var file: File

        public init(kind: FilePreviewKind, path: String? = nil, page: Int = 1, file: File = .loading) {
            self.kind = kind
            self.path = path
            self.page = page
            self.file = file
        }
    }

    /// FilePreviewFile is the copy of a file a preview card shows, read once: the pages of a PDF or
    /// the face of a font, and the thumbnails of the pages, kept by the page and the size they are
    /// made at. Nothing in it changes but its thumbnails, which it makes under a lock, so any thread
    /// lays it out and draws it. Two files are the same when they are one object.
    public final class FilePreviewFile: @unchecked Sendable, Hashable {
        /// The kind the file is read as.
        public let kind: FilePreviewKind
        /// The pages of a PDF, 1 for any other file.
        public let pageCount: Int
        /// The full name of a font, as its own tables write it ("Lora Regular"); nil for another file.
        public let fontName: String?
        private let document: CGPDFDocument?
        private let face: CTFontDescriptor?
        private let thumbnails = Mutex<[String: RowImage]>([:])

        /// The most thumbnails a file keeps, past which the oldest go: a page or two, at a zoom or two.
        private static let thumbnailLimit = 4

        /// The file data holds, read as kind; nil when data is no file of that kind.
        public init?(data: Data, kind: FilePreviewKind) {
            self.kind = kind
            var document: CGPDFDocument?
            var face: CTFontDescriptor?
            var pageCount = 1
            var fontName: String?
            switch kind {
            case .pdf:
                guard let provider = CGDataProvider(data: data as CFData), let read = CGPDFDocument(provider),
                    !read.isEncrypted || read.isUnlocked, read.numberOfPages > 0
                else { return nil }
                document = read
                pageCount = read.numberOfPages
            case .font:
                guard let read = CTFontManagerCreateFontDescriptorFromData(data as CFData) else { return nil }
                face = read
                fontName = CTFontCopyFullName(CTFontCreateWithFontDescriptor(read, 0, nil)) as String
            }
            self.document = document
            self.face = face
            self.pageCount = pageCount
            self.fontName = fontName
        }

        /// The file of key, read from data the first time as kind; nil when data is no file of that
        /// kind. The key names the bytes, as the machine, the session and the asset of a card do: a
        /// row laid out again reads nothing again.
        public static func cached(key: String, data: Data, kind: FilePreviewKind) -> FilePreviewFile? {
            let key = "\(key)#\(kind)"
            if let known = held.withLock({ $0.files[key] }) { return known }
            // Read outside the lock: two threads may read the same file, never wait on each other.
            let file = FilePreviewFile(data: data, kind: kind)
            held.withLock { held in
                guard held.files[key] == nil else { return }
                held.files[key] = .some(file)
                held.order.append(key)
                let excess = held.order.count - fileLimit
                if excess > 0 {
                    for gone in held.order.prefix(excess) { held.files[gone] = nil }
                    held.order.removeFirst(excess)
                }
            }
            return file
        }

        /// The thumbnail of a page of a PDF, on white, at most maxPixelSize on its long edge; nil for a
        /// font, or a page that cannot be drawn.
        public func thumbnail(page: Int, maxPixelSize: Int) -> RowImage? {
            let page = shownPage(page)
            let key = "\(page)@\(maxPixelSize)"
            return thumbnails.withLock { held in
                if let image = held[key] { return image }
                guard let made = renderPage(page, maxPixelSize: maxPixelSize).map(RowImage.init) else { return nil }
                if held.count >= Self.thumbnailLimit { held.removeAll() }
                held[key] = made
                return made
            }
        }

        /// The size of a page of a PDF in points, turned as it is read; nil for a font.
        public func size(page: Int) -> CGSize? {
            document?.page(at: shownPage(page)).map(Self.size(of:))
        }

        /// The font, at size points; nil for a file that is not a font.
        public func font(size: CGFloat) -> NSFont? {
            face.map { CTFontCreateWithFontDescriptor($0, size, nil) as NSFont }
        }

        /// The page a thumbnail shows for the page asked: the first for none, the last past it.
        public func shownPage(_ page: Int) -> Int {
            min(max(page, 1), pageCount)
        }

        public static func == (lhs: FilePreviewFile, rhs: FilePreviewFile) -> Bool { lhs === rhs }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(self))
        }

        /// The files read so far, by their key; nil for bytes that are no file of their kind, so they
        /// are not read again.
        private struct Held {
            var files: [String: FilePreviewFile?] = [:]
            var order: [String] = []
        }

        private static let held = Mutex(Held())
        /// The most files kept, the oldest let go first: the cards of a few conversations.
        private static let fileLimit = 24

        /// The page of the PDF drawn on white, its long edge maxPixelSize pixels.
        private func renderPage(_ index: Int, maxPixelSize: Int) -> CGImage? {
            guard let page = document?.page(at: index), let space = CGColorSpace(name: CGColorSpace.sRGB) else {
                return nil
            }
            let size = Self.size(of: page)
            guard size.width > 0, size.height > 0, maxPixelSize > 0 else { return nil }
            let scale = CGFloat(maxPixelSize) / max(size.width, size.height)
            let pixels = (
                width: max(Int((size.width * scale).rounded()), 1), height: max(Int((size.height * scale).rounded()), 1)
            )
            guard
                let context = CGContext(
                    data: nil, width: pixels.width, height: pixels.height, bitsPerComponent: 8, bytesPerRow: 0,
                    space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { return nil }
            // The page is a sheet of paper, white whatever the appearance, as Quick Look shows it.
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: pixels.width, height: pixels.height))
            context.interpolationQuality = .high
            context.scaleBy(x: CGFloat(pixels.width) / size.width, y: CGFloat(pixels.height) / size.height)
            context.concatenate(
                page.getDrawingTransform(
                    .cropBox, rect: CGRect(origin: .zero, size: size), rotate: 0, preserveAspectRatio: true))
            context.drawPDFPage(page)
            return context.makeImage()
        }

        /// The size of a page as it is read, its crop box turned by its rotation.
        private static func size(of page: CGPDFPage) -> CGSize {
            let box = page.getBoxRect(.cropBox).size
            return abs(page.rotationAngle) % 180 == 90 ? CGSize(width: box.height, height: box.width) : box
        }
    }

    extension ConversationLayouts {
        /// The command that opens the file of a file preview card in Quick Look: a click on its
        /// thumbnail, or the eye of its header.
        public static let filePreviewQuickLookCommand = "card/file-preview/quick-look"

        /// The tallest a thumbnail of a file stands: twice the box of the images of a message, so a
        /// page reads as a page.
        static var filePreviewHeight: CGFloat { Size.messageImageHeight * 2 }

        /// The widest a thumbnail of a file stands, within the width of the card.
        static var filePreviewWidth: CGFloat { filePreviewHeight * 2 }

        /// The longest edge the thumbnail of a page is made at: the largest box, at two pixels a point.
        static var filePreviewPixels: Int { Int(max(filePreviewWidth, filePreviewHeight) * 2) }

        /// The body of a file preview card: the thumbnail of its file, a click on which opens it in
        /// Quick Look, then its path in grey when the title does not say it. A PDF shows its page on
        /// white, as large as the box allows; a font a sentence set in it, then its letters and digits
        /// in grey. While the file comes, a faint box keeps its room; a file that never comes, or
        /// cannot be read, says it has no preview.
        public static func filePreviewBody(_ content: FilePreviewCardContent, width: CGFloat, locale: Locale)
            -> RowLayout
        {
            var result = RowLayout(width: width, height: 0)
            let preview = FilePreviewLayout(content: content, width: width, locale: locale).layout()
            result.append(preview)
            var bottom = preview.height
            if let path = content.path, !path.isEmpty {
                let block = TextBlock(
                    NativeText.label(path, style: .mono, color: .textSecondary), width: width, maximumLines: 1,
                    lineBreak: .byTruncatingHead)
                bottom += Spacing.xs
                result.items.append(.text(block, origin: CGPoint(x: 0, y: bottom), clip: nil))
                bottom += block.size.height
            }
            result.height = bottom
            result.accessibilityLabel = AccessibilityText.sentence([preview.spokenText, content.path])
            return result
        }

        /// The grey tag of the header of a file preview card: the pages of a PDF ("12 pages"), the
        /// page it shows when it is not the first ("Page 3 of 12"), or the name of a font; nil for
        /// nothing to say, as for a PDF of one page or a file not read yet.
        public static func filePreviewTag(_ content: FilePreviewCardContent, locale: Locale) -> String? {
            guard case .ready(let file) = content.file else { return nil }
            switch content.kind {
            case .pdf:
                let page = file.shownPage(content.page)
                let count = file.pageCount
                let tag: LocalizedStringResource? =
                    if page > 1 {
                        LocalizedStringResource("Page \(page) of \(count)", table: "CardFilePreview", bundle: #bundle)
                    } else if count > 1 {
                        LocalizedStringResource("\(count) pages", table: "CardFilePreview", bundle: #bundle)
                    } else {
                        nil
                    }
                return tag?.string(in: locale)
            case .font:
                return file.fontName
            }
        }

        /// The buttons of the header of a file preview card: the eye that opens the file in Quick
        /// Look, once the file is read.
        public static func filePreviewButtons(_ content: FilePreviewCardContent, locale: Locale) -> [CardHeaderButton] {
            guard case .ready = content.file else { return [] }
            return [
                CardHeaderButton(
                    symbol: .read, command: filePreviewQuickLookCommand, label: filePreviewQuickLook(locale: locale))
            ]
        }

        /// "Quick Look", as the Mac names it in the language of locale.
        static func filePreviewQuickLook(locale: Locale) -> String {
            LocalizedStringResource("Quick Look", table: "CardFilePreview", bundle: #bundle).string(in: locale)
        }
    }

    /// FilePreviewLayout lays out the thumbnail of a file preview card, or what stands in its place,
    /// with what VoiceOver reads of it as its label.
    private struct FilePreviewLayout {
        let content: FilePreviewCardContent
        let width: CGFloat
        let locale: Locale

        func layout() -> RowLayout {
            switch content.file {
            case .loading:
                // A PDF keeps the room of a standing page, so the card does not grow when it comes.
                let size =
                    content.kind == .pdf
                    ? CGSize(
                        width: (ConversationLayouts.filePreviewHeight * 3 / 4).rounded(),
                        height: ConversationLayouts.filePreviewHeight)
                    : CGSize(width: Size.messageImageWidth, height: Size.messageImageHeight)
                let box = CGRect(x: 0, y: 0, width: min(size.width, width), height: size.height)
                return RowLayout(
                    width: width, height: box.height, items: [.fill(box, radius: Radius.tight, color: .fill)],
                    accessibilityLabel: LocalizedStringResource(
                        "Loading the preview", table: "CardFilePreview", bundle: #bundle
                    ).string(in: locale))
            case .missing:
                return missing()
            case .ready(let file):
                switch content.kind {
                case .pdf: return page(file) ?? missing()
                case .font: return sample(file) ?? missing()
                }
            }
        }

        /// The page of a PDF, as large as the box of a thumbnail allows, which a click opens in Quick
        /// Look; nil when it cannot be drawn.
        private func page(_ file: FilePreviewFile) -> RowLayout? {
            guard let size = file.size(page: content.page), size.width > 0, size.height > 0 else { return nil }
            // Made once at the largest box, so a resize makes none again.
            guard let image = file.thumbnail(page: content.page, maxPixelSize: ConversationLayouts.filePreviewPixels)
            else { return nil }
            let box = CGSize(
                width: min(width, ConversationLayouts.filePreviewWidth), height: ConversationLayouts.filePreviewHeight)
            let scale = min(box.width / size.width, box.height / size.height)
            let frame = CGRect(
                x: 0, y: 0, width: max((size.width * scale).rounded(), 1),
                height: max((size.height * scale).rounded(), 1))
            let spoken: LocalizedStringResource
            if file.pageCount > 1 {
                let page = file.shownPage(content.page)
                spoken = LocalizedStringResource(
                    "Preview of page \(page) of \(file.pageCount)", table: "CardFilePreview", bundle: #bundle)
            } else {
                spoken = LocalizedStringResource("Preview of the page", table: "CardFilePreview", bundle: #bundle)
            }
            // A page has the corners of the thumbnails of the Mac.
            return RowLayout(
                width: width, height: frame.height,
                items: [.image(image, frame: frame, radius: Radius.tight, fit: .fit)], hits: [quickLook(frame)],
                accessibilityLabel: spoken.string(in: locale))
        }

        /// A sentence set in the font, then its letters and digits in grey, which a click opens in
        /// Quick Look; nil when the font cannot be read.
        private func sample(_ file: FilePreviewFile) -> RowLayout? {
            guard let large = file.font(size: NativeFont.style(.title).pointSize),
                let small = file.font(size: NativeFont.style(.text).pointSize)
            else { return nil }
            // A sentence that sets every letter of the language of the reader.
            let sentence = LocalizedStringResource(
                "The quick brown fox jumps over the lazy dog", table: "CardFilePreview", bundle: #bundle)
            func line(_ string: String, font: NSFont, color: NativeColor, maximumLines: Int) -> TextBlock {
                let text = NSAttributedString(
                    string: string, attributes: [.font: font, .foregroundColor: color.nsColor])
                return TextBlock(
                    text, width: width, maximumLines: maximumLines, lineBreak: .byTruncatingTail, selectable: false)
            }
            let blocks = [
                line(sentence.string(in: locale), font: large, color: .textPrimary, maximumLines: 2),
                line("ABCDEFGHIJKLMNOPQRSTUVWXYZ", font: small, color: .textSecondary, maximumLines: 1),
                line("abcdefghijklmnopqrstuvwxyz 0123456789", font: small, color: .textSecondary, maximumLines: 1),
            ]
            var result = RowLayout(width: width, height: 0)
            var bottom: CGFloat = 0
            var used: CGFloat = 0
            for (index, block) in blocks.enumerated() {
                if index == 1 { bottom += Spacing.xxs }
                result.items.append(.text(block, origin: CGPoint(x: 0, y: bottom), clip: nil))
                bottom += block.size.height
                used = max(used, block.size.width)
            }
            result.height = bottom
            result.hits.append(quickLook(CGRect(x: 0, y: 0, width: used, height: bottom)))
            let name = file.fontName ?? ""
            result.accessibilityLabel = LocalizedStringResource(
                "Sample of the font \(name)", table: "CardFilePreview", bundle: #bundle
            ).string(in: locale)
            return result
        }

        /// The grey line of a file without a preview.
        private func missing() -> RowLayout {
            let text = LocalizedStringResource("No preview", table: "CardFilePreview", bundle: #bundle).string(
                in: locale)
            let block = TextBlock(
                NativeText.label(text, style: .text, color: .textSecondary), width: width, maximumLines: 1,
                selectable: false)
            return RowLayout(
                width: width, height: block.size.height, items: [.text(block, origin: .zero, clip: nil)],
                accessibilityLabel: text)
        }

        /// The hit that opens the file in Quick Look.
        private func quickLook(_ frame: CGRect) -> RowHit {
            let label = ConversationLayouts.filePreviewQuickLook(locale: locale)
            return RowHit(frame, action: .command(ConversationLayouts.filePreviewQuickLookCommand), label: label)
        }
    }
#endif
