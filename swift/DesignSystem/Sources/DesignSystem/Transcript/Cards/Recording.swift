#if os(macOS)
    import AppKit
    import AVFoundation
    import AVKit
    import SwiftUI
    import Synchronization

    /// RecordingCardContent is what a recording card shows: a video the agent recorded, drawn as its
    /// first frame until the reader plays it, and the chapters the reader jumps to.
    public struct RecordingCardContent: Sendable, Hashable {
        /// Chapter is a moment of the video the reader jumps to.
        public struct Chapter: Sendable, Hashable {
            /// When it starts, in seconds from the start of the video.
            public var start: TimeInterval
            /// What happens then, in a few words.
            public var label: String

            public init(start: TimeInterval, label: String) {
                self.start = start
                self.label = label
            }
        }

        /// Video is where the video of a card stands.
        public enum Video: Sendable, Hashable {
            /// Still coming, its width over its height when known: the card keeps its room meanwhile.
            case loading(aspect: CGFloat?)
            /// Read: its first frame, which tells its shape too, and how long it lasts.
            case ready(RecordingPoster)
            /// It could not be fetched, or it is no video the Mac plays.
            case missing
        }

        /// The id of the entry of the card, which names the slot the player stands in.
        public var entryID: String
        public var video: Video
        /// Whether the player stands in place of the first frame, as the reader played it.
        public var isPlaying: Bool
        /// The chapters, in the order they start.
        public var chapters: [Chapter]

        public init(entryID: String, video: Video, isPlaying: Bool = false, chapters: [Chapter] = []) {
            self.entryID = entryID
            self.video = video
            self.isPlaying = isPlaying
            self.chapters = chapters
        }

        /// The chapters the video holds: those that start before its end, all of them while its
        /// length is unknown.
        var shownChapters: [(index: Int, chapter: Chapter)] {
            let end: TimeInterval =
                if case .ready(let poster) = video { poster.duration ?? .infinity } else { .infinity }
            return chapters.enumerated().filter { $0.element.start < end }.map { ($0.offset, $0.element) }
        }
    }

    /// RecordingPoster is what a card reads of a video before it plays: its first frame, upright,
    /// which tells its shape, and how long it lasts, nil when the movie does not say.
    public struct RecordingPoster: Sendable, Hashable {
        public let image: RowImage
        public let duration: TimeInterval?

        public init(image: RowImage, duration: TimeInterval?) {
            self.image = image
            self.duration = duration
        }

        public static func == (lhs: RecordingPoster, rhs: RecordingPoster) -> Bool {
            lhs.image === rhs.image && lhs.duration == rhs.duration
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(ObjectIdentifier(image))
            hasher.combine(duration)
        }
    }

    extension ConversationLayouts {
        /// The tallest a video stands, as a share of the width of the body: the screen of a phone
        /// keeps to it, narrower than the card.
        static let recordingTallest: CGFloat = 0.75
        /// The shape of a video whose shape is not known yet.
        static let recordingDefaultAspect: CGFloat = 16 / 9
        private static let recordingChapterPrefix = "card/recording/chapter/"

        /// The command of the line of a chapter, which plays the video from its start.
        public static func recordingChapterCommand(_ index: Int) -> String { recordingChapterPrefix + "\(index)" }

        /// The chapter a command plays from, nil for another command.
        public static func recordingChapter(of command: String) -> Int? {
            command.hasPrefix(recordingChapterPrefix) ? Int(command.dropFirst(recordingChapterPrefix.count)) : nil
        }

        /// The length of the video as the header of its card writes it, the clock of a player: "0:14",
        /// "1:02:05"; nil until the video is read, or for a movie that does not say.
        public static func recordingTag(_ content: RecordingCardContent, locale: Locale) -> String? {
            guard case .ready(let poster) = content.video, let duration = poster.duration else { return nil }
            return recordingClock(duration, locale: locale)
        }

        /// The body of a recording card: its video, then its chapters. The video stands left at its
        /// own shape, as wide as the body unless it would stand taller than three quarters of it, its
        /// first frame drawn with a quiet play symbol until the reader plays it, which hosts the
        /// player in its slot (`CardBody.slot`). While it comes, a faint box of its shape keeps its
        /// room; one that never comes says so in grey. Each chapter is a line, its start in a column
        /// of grey clocks, its label after it, which plays the video from there unless it never came;
        /// a chapter past the end of the video is left out.
        public static func recordingBody(_ content: RecordingCardContent, width: CGFloat, locale: Locale) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            switch content.video {
            case .ready(let poster):
                let frame = recordingFrame(aspect: poster.image.aspect, width: width)
                let side = IconSize.large.slot
                let glyph = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
                let image = RowLayout(
                    width: frame.width, height: frame.height,
                    items: [
                        .image(poster.image, frame: frame, radius: Radius.small, fit: .fill),
                        .symbol(.play, frame: glyph, size: .large, color: .textSecondary, rotation: 0),
                    ])
                let play = LocalizedStringResource("Play", table: "CardRecording", bundle: #bundle)
                result.append(
                    CardBody.slot(
                        entryID: content.entryID, height: frame.height, poster: image, isActive: content.isPlaying,
                        activateLabel: play.string(in: locale), width: frame.width))
                result.height = frame.height
            case .loading(let aspect):
                let frame = recordingFrame(aspect: aspect ?? recordingDefaultAspect, width: width)
                let side = IconSize.small.points
                let spinner = CGRect(x: frame.midX - side / 2, y: frame.midY - side / 2, width: side, height: side)
                result.items = [
                    .fill(frame, radius: Radius.small, color: .fill), .spinner(spinner, color: .textSecondary),
                ]
                result.height = frame.height
            case .missing:
                let missing = LocalizedStringResource(
                    "Couldn’t load the video.", table: "CardRecording", bundle: #bundle)
                let block = TextBlock(
                    NativeText.label(missing.string(in: locale), style: .text, color: .textSecondary), width: width)
                result.items = [.text(block, origin: .zero, clip: nil)]
                result.height = block.size.height
            }
            let chapters = recordingChapters(
                content.shownChapters, playable: content.video != .missing, width: width, locale: locale)
            if chapters.height > 0 {
                result.append(chapters.offset(down: result.height + Spacing.s))
                result.height += Spacing.s + chapters.height
            }
            result.accessibilityLabel = recordingSpokenText(content, locale: locale)
            return result
        }

        /// What VoiceOver says of the body of a recording card: the video and its length, then a
        /// sentence per chapter, its start in words and its label.
        static func recordingSpokenText(_ content: RecordingCardContent, locale: Locale) -> String {
            let video: LocalizedStringResource =
                switch content.video {
                case .ready(let poster):
                    if let duration = poster.duration {
                        LocalizedStringResource(
                            "Video of \(recordingSpokenTime(duration, locale: locale))", table: "CardRecording",
                            bundle: #bundle)
                    } else {
                        LocalizedStringResource("Video", table: "CardRecording", bundle: #bundle)
                    }
                case .loading: LocalizedStringResource("Video", table: "CardRecording", bundle: #bundle)
                case .missing:
                    LocalizedStringResource("Couldn’t load the video.", table: "CardRecording", bundle: #bundle)
                }
            let chapters = content.shownChapters.map {
                AccessibilityText.sentence([recordingSpokenTime($0.chapter.start, locale: locale), $0.chapter.label])
            }
            return ([video.string(in: locale)] + chapters).joined(separator: "\n")
        }

        /// A moment of a video as a player writes it, to the second below: "0:09", "1:02:05".
        static func recordingClock(_ seconds: TimeInterval, locale: Locale) -> String {
            let whole = Format.wholeSeconds(seconds)
            let pattern: Duration.TimeFormatStyle.Pattern = whole < 3600 ? .minuteSecond : .hourMinuteSecond
            return Duration.seconds(whole).formatted(.time(pattern: pattern).locale(locale))
        }

        /// A moment of a video in words, as VoiceOver says it: "9 seconds", "1 minute, 5 seconds".
        static func recordingSpokenTime(_ seconds: TimeInterval, locale: Locale) -> String {
            Duration.seconds(Format.wholeSeconds(seconds)).formatted(
                .units(allowed: [.hours, .minutes, .seconds], width: .wide).locale(locale))
        }

        /// Where a video of aspect stands in a body width wide: at its top left, as wide as the body
        /// unless it would stand taller than `recordingTallest` of it.
        static func recordingFrame(aspect: CGFloat, width: CGFloat) -> CGRect {
            let aspect = aspect.isFinite && aspect > 0 ? aspect : recordingDefaultAspect
            let videoWidth = min(width, width * recordingTallest * aspect).rounded()
            return CGRect(x: 0, y: 0, width: max(videoWidth, 1), height: max((videoWidth / aspect).rounded(), 1))
        }

        /// The lines of the chapters: the clocks end in one column, on the first baseline of their
        /// label, and each line of a playable video takes the faint fill of a line of tools under the
        /// pointer.
        private static func recordingChapters(
            _ chapters: [(index: Int, chapter: RecordingCardContent.Chapter)], playable: Bool, width: CGFloat,
            locale: Locale
        ) -> RowLayout {
            var result = RowLayout(width: width, height: 0)
            let clocks = chapters.map {
                TextBlock(
                    NativeText.label(
                        recordingClock($0.chapter.start, locale: locale), style: .mono, color: .textSecondary),
                    width: width, maximumLines: 1, selectable: false)
            }
            let column = clocks.map(\.size.width).max() ?? 0
            let labelLeft = column + Spacing.s
            let pad = CGSize(width: Spacing.xs, height: Spacing.xxxs)
            var top: CGFloat = 0
            for ((index, chapter), clock) in zip(chapters, clocks) {
                if top > 0 { top += pad.height * 2 }
                let label = TextBlock(
                    NativeText.label(chapter.label, style: .text), width: max(width - labelLeft, 1), selectable: false)
                let baseline = max(clock.firstBaseline, label.firstBaseline)
                let clockOrigin = CGPoint(x: column - clock.size.width, y: top + baseline - clock.firstBaseline)
                let labelOrigin = CGPoint(x: labelLeft, y: top + baseline - label.firstBaseline)
                result.items += [
                    .text(clock, origin: clockOrigin, clip: nil), .text(label, origin: labelOrigin, clip: nil),
                ]
                let bottom = max(clockOrigin.y + clock.size.height, labelOrigin.y + label.size.height)
                if playable {
                    let line = CGRect(x: 0, y: top, width: width, height: bottom - top)
                    let play = LocalizedStringResource(
                        "Play from \(recordingSpokenTime(chapter.start, locale: locale))", table: "CardRecording",
                        bundle: #bundle)
                    let spoken = AccessibilityText.sentence([chapter.label, play.string(in: locale)])
                    result.hits.append(
                        RowHit(
                            line.insetBy(dx: -pad.width, dy: -pad.height),
                            action: .command(recordingChapterCommand(index)), label: spoken, hoverFill: .fill))
                }
                top = bottom
            }
            result.height = top
            return result
        }
    }

    /// RecordingPosters reads what a recording card draws of a video before it plays, once a video:
    /// its first frame and its length, kept by the key the chat names the video by, its machine, its
    /// session and its asset, so a card laid out again reads nothing. It reads away from the thread
    /// that asks, then has the chat lay the card out again; it holds a bounded number of posters, the
    /// oldest let go first.
    public final class RecordingPosters: Sendable {
        /// The posters of every conversation of the app.
        public static let shared = RecordingPosters()
        /// The longest side a first frame is read at: twice the widest a card draws it, about.
        static let maxPixelSize = 1600

        private struct Held {
            var posters: [String: RecordingPoster] = [:]
            var order: [String] = []
            var reading: Set<String> = []
            var failed: Set<String> = []
        }

        private let held = Mutex(Held())
        private let limit: Int

        /// A store of at most limit posters.
        public init(limit: Int = 24) {
            self.limit = limit
        }

        /// The poster of the video of key, nil until it is read.
        public func poster(for key: String) -> RecordingPoster? {
            held.withLock { $0.posters[key] }
        }

        /// Whether the video of key is no movie the Mac reads.
        public func hasFailed(_ key: String) -> Bool {
            held.withLock { $0.failed.contains(key) }
        }

        /// Reads the video of key from the movie file gives, unless it is read, being read or failed,
        /// then runs done, which lays the card out again. A video whose file does not come failed.
        public func read(
            _ key: String, file: @escaping @Sendable () async -> URL?, then done: @escaping @Sendable () async -> Void
        ) {
            let starts = held.withLock { held in
                guard held.posters[key] == nil, !held.failed.contains(key) else { return false }
                return held.reading.insert(key).inserted
            }
            guard starts else { return }
            Task.detached(priority: .utility) { [self] in
                var poster: RecordingPoster?
                if let url = await file() { poster = await Self.poster(of: url) }
                held.withLock { held in
                    held.reading.remove(key)
                    guard let poster else {
                        held.failed.insert(key)
                        return
                    }
                    held.posters[key] = poster
                    held.order.append(key)
                    let excess = held.order.count - limit
                    if excess > 0 {
                        for gone in held.order.prefix(excess) { held.posters[gone] = nil }
                        held.order.removeFirst(excess)
                    }
                }
                await done()
            }
        }

        /// The first frame of the movie at url, upright, at most maxPixelSize on its long edge, and its
        /// length; nil when it is no movie the Mac reads.
        public static func poster(of url: URL) async -> RecordingPoster? {
            let asset = AVURLAsset(url: url)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixelSize, height: maxPixelSize)
            guard let frame = try? await generator.image(at: .zero) else { return nil }
            let length = try? await asset.load(.duration)
            let duration = length.flatMap { $0.isNumeric && $0.seconds > 0 ? $0.seconds : nil }
            return RecordingPoster(image: RowImage(frame.image), duration: duration)
        }
    }

    /// RecordingPlayer is the player a recording card hosts in its slot once the reader plays it: the
    /// movie file gives under the controls of the Mac, playing as it comes from its start, or from
    /// the chapter the reader chose, and again from each chapter chosen after. Its first frame stands
    /// under it until the movie draws, on the surface of the card; it pauses as it leaves the window.
    public struct RecordingPlayer: View {
        /// Seek is the chapter the reader chose last: its start, and how many the reader chose, so a
        /// chapter chosen twice plays from its start twice.
        public struct Seek: Sendable, Hashable {
            public var start: TimeInterval
            public var count: Int

            public init(start: TimeInterval, count: Int) {
                self.start = start
                self.count = count
            }
        }

        let file: @Sendable () async -> URL?
        let poster: RowImage?
        let seek: Seek?
        @State private var player: AVPlayer?
        @Environment(\.theme) private var theme

        public init(file: @escaping @Sendable () async -> URL?, poster: RowImage?, seek: Seek?) {
            self.file = file
            self.poster = poster
            self.seek = seek
        }

        public var body: some View {
            ZStack {
                if let poster { Image(decorative: poster.image, scale: 1).resizable() }
                if let player { RecordingPlayerView(player: player) }
            }
            .clipShape(.rect(cornerRadius: Radius.small))
            .background(theme.surfaceSecondary)
            .task {
                // Back in the window, it stays where the reader left it.
                guard player == nil, let url = await file(), player == nil else { return }
                let player = AVPlayer(url: url)
                self.player = player
                play(player, from: seek?.start ?? 0)
            }
            .onChange(of: seek) { _, seek in
                if let player, let seek { play(player, from: seek.start) }
            }
            .onDisappear { player?.pause() }
        }

        private func play(_ player: AVPlayer, from start: TimeInterval) {
            player.seek(
                to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
        }
    }

    /// RecordingPlayerView is the player view of AppKit, its controls floating over the movie.
    private struct RecordingPlayerView: NSViewRepresentable {
        let player: AVPlayer

        func makeNSView(context: Context) -> AVPlayerView {
            let view = AVPlayerView()
            view.controlsStyle = .floating
            view.videoGravity = .resizeAspect
            view.showsFullScreenToggleButton = true
            view.player = player
            return view
        }

        func updateNSView(_ view: AVPlayerView, context: Context) {
            if view.player !== player { view.player = player }
        }
    }
#endif
