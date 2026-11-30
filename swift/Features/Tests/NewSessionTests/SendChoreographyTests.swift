import DesignSystem
import SwiftUI
import Testing

@testable import NewSession

@Suite struct SendChoreographyTests {
    @Test func walksTheStagesOneAfterTheOtherOnceSent() {
        let steps = SendChoreography.steps(isSent: true, animated: true)
        #expect(steps.map(\.stage) == [.departing, .rising, .settled])
        #expect(steps.first?.delay == .zero)
        #expect(steps.dropFirst().allSatisfy { $0.delay > .zero })
    }

    @Test func staysQuickSoTheUserNeverWaits() {
        let total = SendChoreography.steps(isSent: true, animated: true).map(\.delay).reduce(.zero, +)
        #expect(total <= .milliseconds(500))
    }

    @Test func goesStraightToTheEndWithoutAnimations() {
        #expect(SendChoreography.steps(isSent: true, animated: false) == [SendChoreography.Step(.settled)])
        for stage in SendChoreography.Stage.allCases {
            #expect(SendChoreography.animation(into: stage, animated: false) == nil)
        }
    }

    @Test func goesBackToComposingWhenNotSent() {
        for animated in [true, false] {
            #expect(SendChoreography.steps(isSent: false, animated: animated) == [SendChoreography.Step(.composing)])
        }
    }

    @Test func risesWithTheAmpleSpring() {
        #expect(SendChoreography.animation(into: .rising, animated: true) == Motion.ample)
        #expect(SendChoreography.animation(into: .departing, animated: true) == Motion.standard)
        #expect(SendChoreography.animation(into: .composing, animated: true) == Motion.standard)
        #expect(SendChoreography.animation(into: .settled, animated: true) == Motion.quick)
    }

    @Test func showsTheMessageInOnePlaceAtATime() {
        for stage in SendChoreography.Stage.allCases {
            #expect(!(stage.showsMessageInField && stage.showsBubble))
            #expect(stage.showsWelcome != stage.isDocked)
        }
        #expect(SendChoreography.Stage.departing.showsMessageInField)
        #expect(SendChoreography.Stage.rising.showsBubble)
        #expect(!SendChoreography.Stage.rising.showsActivity)
        #expect(SendChoreography.Stage.settled.showsActivity)
    }

    @Test func opensTheSessionOnlyOnceTheMessageIsInPlace() {
        #expect(SendChoreography.sessionToOpen(at: .settled, appeared: "ses_1") == "ses_1")
        #expect(SendChoreography.sessionToOpen(at: .settled, appeared: nil) == nil)
        for stage in [SendChoreography.Stage.composing, .departing, .rising] {
            #expect(SendChoreography.sessionToOpen(at: stage, appeared: "ses_1") == nil)
        }
    }
}
