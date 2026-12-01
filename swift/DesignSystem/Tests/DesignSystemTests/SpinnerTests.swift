import AppKit
import QuartzCore
import Testing

@testable import DesignSystem

@MainActor @Suite struct SpinnerTests {
    /// A spinner placed in a window that is never ordered in: nothing shows on screen.
    private func spinnerInAWindow() -> (SpinnerView, NSWindow) {
        let view = SpinnerView(frame: CGRect(x: 0, y: 0, width: 14, height: 14))
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 14, height: 14), styleMask: .borderless, backing: .buffered,
            defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        return (view, window)
    }

    @Test func theRingKeepsAMarginOfOneLineWidth() {
        let ring = SpinnerRing(side: 14)

        #expect(ring.lineWidth == 2)
        #expect(ring.radius == 5)
        #expect(ring.path(yUp: true).boundingBoxOfPath.width <= 10.001)
    }

    @Test func turnsOnlyWhileTheAppAnimatesAndTheMotionIsNotReduced() {
        #expect(Spinner.turns(reduceMotion: false, animatesMotion: true))
        #expect(!Spinner.turns(reduceMotion: true, animatesMotion: true))
        #expect(!Spinner.turns(reduceMotion: false, animatesMotion: false))
        #expect(!Spinner.turns(reduceMotion: true, animatesMotion: false))
    }

    @Test func theRingTurnsOnItsLayerAtThePaceOfTheMotion() throws {
        let (view, window) = spinnerInAWindow()
        defer { window.contentView = nil }

        view.turns = true

        let turn = try #require(view.ring.animation(forKey: SpinnerTurn.key) as? CABasicAnimation)
        #expect(turn.keyPath == "transform.rotation.z")
        #expect(turn.duration == Motion.rotationPeriod)
        #expect(turn.repeatCount == .infinity)
        #expect((turn.toValue as? CGFloat).map(abs) == 2 * .pi)
    }

    @Test func theRingTurnsOnlyInAWindow() {
        let view = SpinnerView(frame: CGRect(x: 0, y: 0, width: 14, height: 14))
        view.turns = true
        #expect(view.ring.animation(forKey: SpinnerTurn.key) == nil)

        let window = NSWindow(
            contentRect: view.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = view
        #expect(view.ring.animation(forKey: SpinnerTurn.key) != nil)

        window.contentView = nil
        #expect(view.ring.animation(forKey: SpinnerTurn.key) == nil)
    }

    @Test func theRingStandsStillWhenTheMotionIsReduced() {
        let (view, window) = spinnerInAWindow()
        defer { window.contentView = nil }
        view.turns = true

        view.turns = false

        #expect(view.ring.animation(forKey: SpinnerTurn.key) == nil)
    }

    @Test func aTurnRunningCarriesOnWhenTheViewIsUpdated() throws {
        let (view, window) = spinnerInAWindow()
        defer { window.contentView = nil }
        view.turns = true
        let first = try #require(view.ring.animation(forKey: SpinnerTurn.key))

        view.turns = true
        view.redraw()

        #expect(view.ring.animation(forKey: SpinnerTurn.key) === first)
    }
}
