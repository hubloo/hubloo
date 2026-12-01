import AppKit
import SwiftUI
import Testing

@testable import DesignSystem

/// The tests read the tokens at a zoom through `Zoom.with`, never through the zoom of the app, which
/// the tests running beside them read.
@Suite struct ZoomLevelTests {
    @Test func theLevelsGoFromTheSmallestToTheLargestThroughTheActualSize() {
        #expect(Zoom.levels.map(\.percent) == [85, 90, 100, 110, 120, 135, 150])
        #expect(Zoom.levels.contains(.actualSize))
        #expect(Zoom.actualSize.factor == 1)
    }

    @Test func eachStepGoesToTheNextLevelAndStopsAtTheEnds() {
        #expect(Zoom.actualSize.larger?.percent == 110)
        #expect(Zoom.actualSize.smaller?.percent == 90)
        #expect(Zoom(percent: 150).larger == nil)
        #expect(Zoom(percent: 85).smaller == nil)
        var zoom = Zoom.actualSize
        var steps: [Int] = []
        while let next = zoom.larger {
            steps.append(next.percent)
            zoom = next
        }
        #expect(steps == [110, 120, 135, 150])
    }

    @Test(arguments: [(100, 100), (104, 100), (95, 90), (133, 135), (10, 85), (400, 150), (-50, 85)])
    func aValueKeptByHandTakesTheNearestLevel(kept: Int, level: Int) {
        #expect(Zoom(percent: kept).percent == level)
    }

    @Test func measuresRoundToTheHalfPointAndTextsToTheWholePoint() {
        let larger = Zoom(percent: 110)
        #expect(larger.points(8) == 9)
        #expect(larger.points(3) == 3.5)
        #expect(Zoom(percent: 85).points(1) == 1, "a hairline stays a line")
        #expect(Zoom(percent: 150).points(1) == 1.5)
        #expect(larger.textPoints(13) == 14)
        #expect(Zoom(percent: 150).textPoints(13) == 20)
        #expect(Zoom.actualSize.points(13) == 13)
    }

    @Test func theSwitchesOfTheSystemTakeTheSizeNearestTheZoom() {
        #expect(Zoom(percent: 85).controlSize == .mini)
        #expect(Zoom.actualSize.controlSize == .small)
        #expect(Zoom(percent: 110).controlSize == .small)
        #expect(Zoom(percent: 150).controlSize == .regular)
    }

    @Test func aScopedZoomHoldsForTheCodeItRunsAndNoLonger() {
        let outside = Zoom.current
        Zoom.with(Zoom(percent: 150)) {
            #expect(Zoom.current.percent == 150)
            Zoom.with(Zoom(percent: 90)) { #expect(Zoom.current.percent == 90) }
            #expect(Zoom.current.percent == 150)
        }
        #expect(Zoom.current == outside)
    }
}

@Suite struct ZoomTokenTests {
    private let large = Zoom(percent: 150)

    @Test func theTokensScaleWithTheZoom() {
        Zoom.with(large) {
            #expect(Spacing.s == 12)
            #expect(Spacing.hairline == 1.5)
            #expect(Radius.card == 21)
            #expect(Size.control == 42)
            #expect(Size.composer == 1080)
            #expect(Spacing.chatSide == 36, "the margins of the conversation zoom too")
            #expect(Size.bubble(in: 400) == 292, "the bubble leaves its indent of 108 points at the zoom")
            #expect(Size.bubble(in: 1_000) == 750, "and takes the same share")
            #expect(Size.messageImageWidth == 240)
            #expect(TextStyle.text.size == 20)
            #expect(TextStyle.title.size == 33)
            #expect(IconSize.medium.points == 20)
            #expect(IconSize.medium.slot == 30)
        }
    }

    @Test func theMeasuresOfTheWindowsStayAsTheyAre() {
        for zoom in Zoom.levels {
            Zoom.with(zoom) {
                #expect(Size.titleBar == 52)
                #expect(Size.windowWidth == 1180)
                #expect(Size.windowMinimumHeight == 520)
                #expect(Size.sidebar == 260)
                #expect(Size.chatMinimum == 440)
                #expect(Size.trafficLights == 79 + Spacing.m)
                #expect(Size.titleBarInset == (Size.titleBar - Size.profileBlock) / 2)
            }
        }
    }

    @Test func everyLevelKeepsTheOrderOfTheTokens() {
        for zoom in Zoom.levels {
            Zoom.with(zoom) {
                let spacings =
                    [Spacing.hairline, Spacing.xxxs, Spacing.inset, Spacing.xxs, Spacing.xs, Spacing.s]
                    + [Spacing.sm, Spacing.m, Spacing.l, Spacing.xl]
                #expect(spacings == spacings.sorted(), "\(zoom.percent)")
                let styles: [TextStyle] = [.title, .sectionTitle, .text, .heading, .subtitle]
                let sizes = styles.map(\.size)
                #expect(sizes == sizes.sorted(by: >), "\(zoom.percent)")
                #expect(sizes.allSatisfy { $0 == $0.rounded() }, "\(zoom.percent): whole points")
                let icons = IconSize.allCases.map(\.points)
                #expect(icons == icons.sorted(), "\(zoom.percent)")
                for size in IconSize.allCases { #expect(size.slot > size.points) }
            }
        }
    }

    @Test func aLargerZoomMakesEveryTokenLarger() {
        let levels = Zoom.levels
        for (smaller, larger) in zip(levels, levels.dropFirst()) {
            let measure = { (zoom: Zoom) in
                Zoom.with(zoom) { [Spacing.m, Spacing.xl, Radius.card, Size.control, TextStyle.text.size] }
            }
            #expect(zip(measure(smaller), measure(larger)).allSatisfy { $0 < $1 }, "\(smaller.percent)")
        }
    }

    @Test func theReadingSizeOfTheChatMultipliesWithTheZoom() {
        #expect(ReadingRole.text.size(at: .large, zoom: large) == ((13 + 2) * 1.5).rounded())
        #expect(ReadingRole.text.size(at: .small, zoom: Zoom(percent: 90)) == ((13 - 1) * 0.9).rounded())
        for zoom in Zoom.levels {
            #expect(ReadingRole.text.size(at: .medium, zoom: zoom) == TextStyle.text.size(at: zoom))
            #expect(ReadingRole.code.size(at: .medium, zoom: zoom) == TextStyle.mono.size(at: zoom))
            #expect(ReadingRole.text.size(at: .small, zoom: zoom) < ReadingRole.text.size(at: .large, zoom: zoom))
        }
        #expect(Zoom.with(large) { ReadingRole.heading(1).size(at: .medium) } == 30)
    }

    @Test func theFontsOfAppKitFollowTheZoom() {
        Zoom.with(Zoom(percent: 120)) {
            #expect(NativeFont.style(.text).pointSize == 16)
            #expect(NativeFont.reading(.text, at: .medium).pointSize == 16)
            #expect(NativeFont.inlineCode(.text, at: .medium).pointSize == 15)
            #expect(TextStyle.text.nsFont.pointSize == 16)
        }
    }

    @Test func aRowKeepsTheZoomItWasLaidOutAtForItsDrawing() {
        let rendered = RenderedMarkdown.render("Un paragraphe.")
        let laid = Zoom.with(large) { MarkdownLayout(readingSize: .medium, key: "m").layout(rendered, width: 400) }
        #expect(laid.zoom == large)
        #expect(laid.offset(right: 10, down: 10).zoom == large, "a row placed in another keeps it")
        #expect(RowLayout.empty(width: 1).zoom == Zoom.current)
    }

    @Test func aMessageOfTheConversationLaysOutLargerAtALargerZoom() {
        let rendered = RenderedMarkdown.render("## Titre\n\nUn paragraphe assez long pour tenir sur une ligne.")
        let layout = { (zoom: Zoom) in
            Zoom.with(zoom) { MarkdownLayout(readingSize: .medium, key: "m").layout(rendered, width: 2_000) }
        }
        let actual = layout(.actualSize)
        let zoomed = layout(large)
        #expect(zoomed.height > actual.height * 1.3)
        #expect(zoomed.height < actual.height * 1.7)
        let fonts = zoomed.texts.compactMap { $0.block.text.attribute(.font, at: 0, effectiveRange: nil) as? NSFont }
        #expect(fonts.contains { $0.pointSize == 20 })
    }
}
