import AVFoundation
import Testing

@testable import DesignSystem

#if os(macOS)
    import AppKit
#endif

/// The body of the recording card: its video at its shape, drawn as its first frame until it plays
/// in its slot, its chapters, what VoiceOver says of it, and the first frame read from a movie.
@Suite struct CardRecordingTests {
    private let width: CGFloat = 466
    private let english = Locale(identifier: "en")
    private let french = Locale(identifier: "fr")
    private let chapters = [
        RecordingCardContent.Chapter(start: 3.2, label: "Code sent"),
        RecordingCardContent.Chapter(start: 9.8, label: "The code expired"),
        RecordingCardContent.Chapter(start: 3725, label: "Much later"),
    ]

    /// A first frame width by height pixels.
    private func frame(_ width: Int, _ height: Int) throws -> RowImage {
        let context = try #require(
            CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        return RowImage(try #require(context.makeImage()))
    }

    private func ready(_ image: RowImage, duration: TimeInterval? = 14) -> RecordingCardContent.Video {
        .ready(RecordingPoster(image: image, duration: duration))
    }

    private func images(_ layout: RowLayout) -> [CGRect] {
        layout.items.compactMap { item in
            if case .image(_, let frame, _, _) = item { frame } else { nil }
        }
    }

    private func strings(_ layout: RowLayout) -> [String] {
        layout.texts.map(\.block.text.string)
    }

    @Test func aVideoStandsAtItsShapeAsItsFirstFrameUntilItPlays() throws {
        let poster = try frame(160, 90)
        let content = RecordingCardContent(entryID: "itm_1", video: ready(poster))

        let still = ConversationLayouts.recordingBody(content, width: width, locale: english)

        let video = CGRect(x: 0, y: 0, width: width, height: (width * 9 / 16).rounded())
        #expect(images(still) == [video], "as wide as the body, at its shape")
        #expect(still.height == video.height)
        #expect(still.hits.map(\.action) == [.command(CardCommand.activate)], "a click plays it")
        #expect(still.hits.first?.frame == video && still.hits.first?.label == "Play")
        #expect(still.slots.isEmpty)
        let glyphs: [(CGRect, NativeColor)] = still.items.compactMap { item in
            if case .symbol(.play, let frame, _, let color, _) = item { (frame, color) } else { nil }
        }
        #expect(glyphs.count == 1 && glyphs.first?.1 == .textSecondary, "a quiet grey play symbol")
        #expect(
            abs((glyphs.first?.0.midX ?? 0) - video.midX) < 1 && abs((glyphs.first?.0.midY ?? 0) - video.midY) < 1,
            "in the middle of the frame")
        let inFrench = ConversationLayouts.recordingBody(content, width: width, locale: french)
        #expect(inFrench.hits.first?.label == "Lire")

        var playing = content
        playing.isPlaying = true
        let hosted = ConversationLayouts.recordingBody(playing, width: width, locale: english)
        #expect(hosted.slots.map(\.key) == [CardCommand.slot("itm_1")])
        #expect(hosted.slots.first?.frame == video, "the player stands on its first frame")
        #expect(hosted.hits.isEmpty)
        #expect(hosted.height == still.height, "playing changes no height")
    }

    @Test func aTallVideoKeepsToThreeQuartersOfTheWidth() throws {
        let phone = RecordingCardContent(entryID: "itm_1", video: ready(try frame(90, 195)))

        let layout = ConversationLayouts.recordingBody(phone, width: width, locale: english)

        let frame = try #require(images(layout).first)
        #expect(abs(frame.height - width * ConversationLayouts.recordingTallest) <= 1)
        #expect(abs(frame.width - frame.height * 90 / 195) <= 1)
        #expect(frame.minX == 0, "on the left of the body")
    }

    @Test func chaptersPlayTheVideoFromTheirStart() throws {
        let content = RecordingCardContent(entryID: "itm_1", video: ready(try frame(160, 90)), chapters: chapters)

        let layout = ConversationLayouts.recordingBody(content, width: width, locale: english)

        // The third starts past the end of the video.
        #expect(strings(layout) == ["0:03", "Code sent", "0:09", "The code expired"])
        let video = try #require(images(layout).first)
        let lines = layout.hits.filter { $0.action != .command(CardCommand.activate) }
        #expect(
            lines.map(\.action) == [0, 1].map { .command(ConversationLayouts.recordingChapterCommand($0)) })
        #expect(lines.allSatisfy { $0.hoverFill == .fill })
        #expect(lines.allSatisfy { $0.frame.minY > video.maxY }, "under the video")
        #expect((lines.first?.frame.maxY ?? 0) <= (lines.last?.frame.minY ?? 0), "one line each")
        #expect(lines.map(\.label) == ["Code sent, Play from 3 seconds", "The code expired, Play from 9 seconds"])
        // The clocks end in one column, grey and monospaced, the labels after them.
        let clocks = layout.texts.filter { $0.block.text.string.hasPrefix("0:") }
        let labels = layout.texts.filter { !$0.block.text.string.hasPrefix("0:") }
        #expect(Set(clocks.map { $0.origin.x + $0.block.size.width }).count == 1)
        #expect(Set(labels.map(\.origin.x)).count == 1 && (labels.first?.origin.x ?? 0) > (clocks.first?.origin.x ?? 0))
        let font = clocks.first?.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let grey = clocks.first?.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        #expect(font?.isFixedPitch == true && grey == NativeColor.textSecondary.nsColor)
        #expect(layout.height >= (layout.hits.map(\.frame.maxY).max() ?? 0) - Spacing.xxxs)

        // While its length is unknown, every chapter shows, written to the hour past an hour.
        let unknown = RecordingCardContent(
            entryID: "itm_1", video: ready(try frame(160, 90), duration: nil), chapters: chapters)
        #expect(strings(ConversationLayouts.recordingBody(unknown, width: width, locale: english)).contains("1:02:05"))
        #expect(ConversationLayouts.recordingChapter(of: ConversationLayouts.recordingChapterCommand(2)) == 2)
        #expect(ConversationLayouts.recordingChapter(of: CardCommand.activate) == nil)
    }

    @Test func aVideoThatComesKeepsItsRoomAndOneThatFailsSaysSo() {
        let coming = RecordingCardContent(entryID: "itm_1", video: .loading(aspect: nil), chapters: chapters)
        let layout = ConversationLayouts.recordingBody(coming, width: width, locale: english)
        let box = CGRect(x: 0, y: 0, width: width, height: (width * 9 / 16).rounded())
        let fills: [(CGRect, NativeColor)] = layout.items.compactMap { item in
            if case .fill(let frame, _, let color) = item { (frame, color) } else { nil }
        }
        #expect(fills.map(\.0) == [box] && fills.map(\.1) == [.fill], "a faint box of a video")
        #expect(layout.items.contains { if case .spinner = $0 { true } else { false } })
        #expect(layout.hits.allSatisfy { $0.action != .command(CardCommand.activate) }, "nothing to play yet")
        #expect(strings(layout).contains("1:02:05"), "every chapter, its length unknown")
        let square = ConversationLayouts.recordingBody(
            RecordingCardContent(entryID: "itm_1", video: .loading(aspect: 1)), width: width, locale: english)
        #expect(square.height == (width * ConversationLayouts.recordingTallest).rounded())

        let missing = RecordingCardContent(entryID: "itm_1", video: .missing)
        let inEnglish = ConversationLayouts.recordingBody(missing, width: width, locale: english)
        let inFrench = ConversationLayouts.recordingBody(missing, width: width, locale: french)
        #expect(strings(inEnglish) == ["Couldn’t load the video."] && inEnglish.hits.isEmpty)
        #expect(strings(inFrench) == ["Impossible de charger la vidéo."])
        let grey = inEnglish.texts.first?.block.text.attribute(.foregroundColor, at: 0, effectiveRange: nil)
        #expect(grey as? NSColor == NativeColor.textSecondary.nsColor)
        let listed = ConversationLayouts.recordingBody(
            RecordingCardContent(entryID: "itm_1", video: .missing, chapters: chapters), width: width, locale: english)
        #expect(strings(listed).contains("Code sent") && listed.hits.isEmpty, "its chapters, which play nothing")
    }

    @Test func aRecordingSaysItsLengthAndItsChapters() throws {
        let content = RecordingCardContent(
            entryID: "itm_1", video: ready(try frame(160, 90), duration: 24), chapters: Array(chapters.prefix(2)))

        let inEnglish = ConversationLayouts.recordingBody(content, width: width, locale: english)
        let inFrench = ConversationLayouts.recordingBody(content, width: width, locale: french)

        #expect(
            inEnglish.spokenText.components(separatedBy: "\n") == [
                "Video of 24 seconds", "3 seconds, Code sent", "9 seconds, The code expired",
            ])
        // French writes a number and its unit with a no-break space between them.
        #expect(
            inFrench.spokenText.components(separatedBy: "\n") == [
                "Vidéo de 24\u{A0}secondes", "3\u{A0}secondes, Code sent", "9\u{A0}secondes, The code expired",
            ])
        let line = inFrench.hits.first { $0.action == .command(ConversationLayouts.recordingChapterCommand(0)) }
        #expect(line?.label == "Code sent, Lire depuis 3\u{A0}secondes")
        let coming = RecordingCardContent(entryID: "itm_1", video: .loading(aspect: nil))
        #expect(ConversationLayouts.recordingBody(coming, width: width, locale: french).spokenText == "Vidéo")

        // The header writes its length as a player does; nothing until it is known.
        #expect(ConversationLayouts.recordingTag(content, locale: english) == "0:24")
        let long = RecordingCardContent(entryID: "itm_1", video: ready(try frame(160, 90), duration: 3725.9))
        #expect(ConversationLayouts.recordingTag(long, locale: french) == "1:02:05")
        #expect(ConversationLayouts.recordingTag(coming, locale: english) == nil)
        #expect(
            ConversationLayouts.recordingTag(RecordingCardContent(entryID: "", video: .missing), locale: english) == nil
        )
    }

    @Test func theFirstFrameOfAMovieIsReadOnceWithItsLength() async throws {
        let url = try await Self.movie(width: 160, height: 90, seconds: 2)
        defer { try? FileManager.default.removeItem(at: url) }

        let poster = try #require(await RecordingPosters.poster(of: url))
        #expect(abs(poster.image.aspect - 16 / 9) < 0.01)
        #expect(abs((poster.duration ?? 0) - 2) < 0.2)

        let posters = RecordingPosters(limit: 1)
        let read = AsyncStream.makeStream(of: Void.self)
        posters.read("a", file: { url }, then: { read.continuation.yield() })
        var reads = read.stream.makeAsyncIterator()
        _ = await reads.next()
        let kept = try #require(posters.poster(for: "a"))
        posters.read("a", file: { url }, then: { Issue.record("a poster read is not read again") })
        #expect(posters.poster(for: "a") == kept)

        let notAMovie = url.deletingPathExtension().appendingPathExtension("txt")
        try Data("not a movie".utf8).write(to: notAMovie)
        defer { try? FileManager.default.removeItem(at: notAMovie) }
        posters.read("b", file: { notAMovie }, then: { read.continuation.yield() })
        _ = await reads.next()
        #expect(posters.hasFailed("b") && posters.poster(for: "b") == nil)
        #expect(posters.poster(for: "a") == kept, "a failure takes no room")
        posters.read("d", file: { nil }, then: { read.continuation.yield() })
        _ = await reads.next()
        #expect(posters.hasFailed("d"), "a video whose file does not come")

        posters.read("c", file: { url }, then: { read.continuation.yield() })
        _ = await reads.next()
        #expect(posters.poster(for: "c") != nil && posters.poster(for: "a") == nil, "the oldest let go first")
    }

    /// A movie of seconds of grey frames, width by height pixels, in a temporary file.
    static func movie(width: Int, height: Int, seconds: Int) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("recording-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(
            mediaType: .video,
            outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: input,
            sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
            ])
        writer.add(input)
        #expect(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        let rate: Int32 = 10
        for index in 0..<(seconds * Int(rate)) {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(5)) }
            let pool = try #require(adaptor.pixelBufferPool)
            var made: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made)
            let buffer = try #require(made)
            CVPixelBufferLockBaseAddress(buffer, [])
            if let base = CVPixelBufferGetBaseAddress(buffer) {
                memset(base, 0x80, CVPixelBufferGetDataSize(buffer))
            }
            CVPixelBufferUnlockBaseAddress(buffer, [])
            adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: rate))
        }
        input.markAsFinished()
        await writer.finishWriting()
        #expect(writer.status == .completed)
        return url
    }
}
