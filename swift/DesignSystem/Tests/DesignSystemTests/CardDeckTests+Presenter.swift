import AppKit
import Synchronization
import Testing

@testable import DesignSystem

/// The images of a deck its window presents: the slides whose images it holds as it steps, and the
/// size it decodes them at.
@MainActor
@Suite struct DeckPresentedImagesTests {
    /// One decode a test asked for: the id of its asset, its size, and whether it ran on the main
    /// thread.
    private struct Asked {
        let id: String
        let pixels: Int
        let onMain: Bool
    }

    /// The decodes a test asked for.
    private final class Decodes: Sendable {
        private let held = Mutex<[Asked]>([])

        var asked: [Asked] { held.withLock { $0 } }

        /// Decodes the image of id: an image of one pixel, as any asset gives.
        func decode(_ id: String, _ pixels: Int) -> RowImage? {
            held.withLock { $0.append(Asked(id: id, pixels: pixels, onMain: Thread.isMainThread)) }
            let context = CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            return context?.makeImage().map(RowImage.init)
        }
    }

    /// A deck of count slides, each with an image of its own, "img_<index>", shown at shown.
    private func deck(_ count: Int, shown: Int = 0) -> DeckCardContent {
        DeckCardContent(
            slides: (0..<count).map { index in
                DeckCardContent.Slide(
                    layout: .image, markdown: "## Slide \(index)",
                    picture: DeckCardContent.Picture(id: "img_\(index)", aspect: 2))
            }, shown: shown)
    }

    @Test func theWindowKeepsTheSlideShownAndItsNeighbours() {
        #expect(DeckPresentedImages.kept(around: 2, count: 5) == [2, 3, 1], "the one shown, the next, the previous")
        #expect(DeckPresentedImages.kept(around: 0, count: 5) == [0, 1], "the first has none before it")
        #expect(DeckPresentedImages.kept(around: 4, count: 5) == [4, 3], "the last has none after it")
        #expect(DeckPresentedImages.kept(around: 0, count: 1) == [0])
        #expect(DeckPresentedImages.kept(around: 0, count: 0).isEmpty)
    }

    @Test func theImagesAreDecodedAtTheSizeOfTheScreen() {
        let laptop = DeckPresentedImages.pixels(screen: CGSize(width: 1512, height: 982), scale: 2)
        let external = DeckPresentedImages.pixels(screen: CGSize(width: 1920, height: 1080), scale: 1)
        let large = DeckPresentedImages.pixels(screen: CGSize(width: 2560, height: 1440), scale: 2)
        let standing = DeckPresentedImages.pixels(screen: CGSize(width: 1080, height: 1920), scale: 1)

        #expect(laptop == 3024, "the long edge in pixels, with the backing scale of the screen")
        #expect(external == 1920)
        #expect(large == RowImage.maximumPixelSize, "never past the most an image of a card is decoded at")
        #expect(standing == 1920, "the long edge, whichever it is")
        #expect(DeckPresentedImages.pixels(of: nil) == RowImage.maximumPixelSize)
    }

    @Test func aStepLetsGoOfTheSlideItLeavesAndDecodesTheNextAhead() async {
        let decodes = Decodes()
        let images = DeckPresentedImages(deck(6, shown: 2), pixels: 3024) { decodes.decode($0, $1) }

        #expect(images.images.isEmpty, "nothing is decoded before the window shows a slide")
        images.show(2)
        await images.decoded()
        #expect(Set(images.images.keys) == ["img_1", "img_2", "img_3"])
        #expect(images.slide(2)?.picture?.image != nil && images.slide(3)?.picture?.image != nil)
        #expect(images.slide(0)?.picture?.image == nil, "a slide two steps away holds no image")

        images.show(3)
        #expect(images.slide(3)?.picture?.image != nil, "the slide stepped to shows its image at once")
        await images.decoded()
        #expect(Set(images.images.keys) == ["img_2", "img_3", "img_4"], "the slide left behind is let go")
        #expect(decodes.asked.map(\.id).sorted() == ["img_1", "img_2", "img_3", "img_4"], "each decoded once")
        #expect(decodes.asked.allSatisfy { $0.pixels == 3024 }, "at the size of the screen")
        #expect(decodes.asked.allSatisfy { !$0.onMain }, "away from the main thread")
    }

    @Test func anotherScreenDecodesTheImagesHeldAgainAtItsSize() async {
        let decodes = Decodes()
        let images = DeckPresentedImages(deck(3), pixels: 3024) { decodes.decode($0, $1) }
        images.show(0)
        await images.decoded()

        images.decode(at: 1920)
        await images.decoded()

        #expect(images.pixels == 1920)
        #expect(Set(images.images.keys) == ["img_0", "img_1"])
        #expect(decodes.asked.filter { $0.pixels == 1920 }.map(\.id).sorted() == ["img_0", "img_1"])
    }

    @Test func anImageThatGivesNothingToDecodeDrawsMissingAndIsNotAskedAgain() async {
        let decodes = Decodes()
        let images = DeckPresentedImages(deck(3), pixels: 1024) { id, pixels in
            let image = decodes.decode(id, pixels)
            return id == "img_1" ? nil : image
        }

        images.show(0)
        await images.decoded()
        #expect(images.slide(1)?.picture?.image == nil && images.slide(1)?.picture?.isMissing == true)
        #expect(images.slide(0)?.picture?.isMissing == false)
        images.show(1)
        await images.decoded()
        images.show(0)
        await images.decoded()

        #expect(images.failed == ["img_1"] && images.images["img_1"] == nil)
        #expect(decodes.asked.map(\.id).sorted() == ["img_0", "img_1", "img_2"], "img_1 is not tried again")
    }

    @Test func theDeckPresentedHoldsNoImageOfItsOwnNorDecodesAMissingOne() async {
        let decodes = Decodes()
        var content = deck(2)
        content.slides[0].picture?.image = decodes.decode("given", 1)
        content.slides[1].picture?.isMissing = true
        let images = DeckPresentedImages(content, pixels: 1024) { decodes.decode($0, $1) }

        #expect(images.content.slides.allSatisfy { $0.picture?.image == nil }, "the images given are let go")
        images.show(0)
        await images.decoded()
        #expect(decodes.asked.map(\.id) == ["given", "img_0"], "an image that could not be fetched is not asked")
        #expect(images.slide(1)?.picture?.isMissing == true)
        #expect(images.slide(2) == nil)
    }
}
