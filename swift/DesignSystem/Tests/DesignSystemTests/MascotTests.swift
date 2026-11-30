import SwiftUI
import Testing

@testable import DesignSystem

@Suite struct MascotTests {
    @Test func theStandardAvatarIsLegible() {
        #expect(MascotStyle.standard.isLegible)
    }

    @Test func aMascotOfTheColorOfItsBackgroundIsNotLegible() {
        #expect(!MascotStyle(mascot: .drop, background: .ink, color: .ink).isLegible)
        #expect(!MascotStyle.isLegible(.orange, on: .orange))
        #expect(!MascotStyle.isLegible(.white, on: .cream))
        #expect(!MascotStyle.isLegible(.white, on: .orange))
    }

    @Test func aNewBackgroundSwapsAColorThatWouldMeltIntoIt() {
        let style = MascotStyle(mascot: .robot, background: .ink, color: .white).on(.cream)
        #expect(style.background == .cream)
        #expect(style.mascot == .robot)
        #expect(style.color == MascotStyle.suggestedColor(on: .cream))
        #expect(style.isLegible)
    }

    @Test func aColorThatWouldMeltIntoTheBackgroundIsNotTaken() {
        let style = MascotStyle(mascot: .ghost, background: .cream, color: .ink)
        #expect(style.colored(.white) == style)
        #expect(MascotStyle(mascot: .ghost, background: .ink, color: .white).colored(.yellow).color == .yellow)
    }

    @Test func aNewBackgroundKeepsAColorThatStandsOut() {
        let style = MascotStyle(mascot: .robot, background: .cream, color: .yellow).on(.ink)
        #expect(style.color == .yellow)
    }

    @Test func contrastingPairsAreLegible() {
        #expect(MascotStyle.isLegible(.white, on: .ink))
        #expect(MascotStyle.isLegible(.ink, on: .cream))
        #expect(MascotStyle.isLegible(.white, on: .blue))
    }

    @Test(arguments: MascotBackground.allCases)
    func theSuggestedColorIsLegibleOnEveryBackground(background: MascotBackground) {
        #expect(MascotStyle.isLegible(MascotStyle.suggestedColor(on: background), on: background))
    }

    @Test(arguments: Mascot.allCases)
    func everyMascotHasABodyAndAFaceInsideItsSquare(mascot: Mascot) {
        let square = CGRect(x: 0, y: 0, width: 32, height: 32)
        for part in [MascotPart.body, .face] {
            let bounds = MascotPaths.path(of: mascot, part: part).boundingRect
            #expect(!bounds.isEmpty, "\(mascot) \(part)")
            #expect(square.contains(bounds), "\(mascot) \(part)")
        }
    }

    @Test func theShapeScalesToItsFrame() {
        let path = MascotShape(.drop, part: .body).path(in: CGRect(x: 0, y: 0, width: 64, height: 64))
        let unit = MascotPaths.path(of: .drop, part: .body).boundingRect
        #expect(abs(path.boundingRect.width - unit.width * 2) < 0.01)
    }
}
