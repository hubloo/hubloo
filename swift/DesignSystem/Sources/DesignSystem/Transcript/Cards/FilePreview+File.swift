#if os(macOS)
    import AppKit
    import CoreText
    import Synchronization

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
#endif
