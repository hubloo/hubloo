import FeatureTesting
import Testing

/// The rule every budget test of the performance keeps its run by.
@Suite struct BestRunTests {
    /// Under bounds a number, as a budget of work does.
    private struct Under: RunBudget {
        let bound: Int

        func holds(_ run: Int) -> Bool { run < bound }

        func overrun(_ run: Int) -> Double { Double(run) / Double(bound) }
    }

    /// frames are a hundred frames, each working milliseconds, but for the slow ones of slowest.
    private func frames(_ milliseconds: Double, slow: Int = 0, slowest: Double = 0) -> FrameStats {
        FrameStats(
            (0..<100).map { index in
                .microseconds(Int((index < slow ? slowest : milliseconds) * 1_000))
            })
    }

    @Test func theFirstRunThatHoldsTheBudgetEndsTheRuns() {
        var runs = [12, 7, 3].makeIterator()
        var measured = 0
        let kept = bestRun(of: 3, within: Under(bound: 10)) {
            measured += 1
            return runs.next() ?? 0
        }
        #expect(kept == 7)
        #expect(measured == 2, "a run that holds needs no other")
    }

    @Test func noRunHoldingKeepsTheClosest() {
        var runs = [14, 11, 13].makeIterator()
        var betweens = 0
        let kept = bestRun(of: 3, within: Under(bound: 10), between: { betweens += 1 }, { runs.next() ?? 0 })
        #expect(kept == 11)
        #expect(betweens == 2, "the machine rests before each run but the first")
    }

    @Test func aRunMustHoldTheWholeBudget() {
        let budget = FrameBudget(p95: 8.3, hitchRate: 0.02)
        let fewHitchesButSlow = frames(8.32)
        let fastButHitching = frames(2, slow: 4, slowest: 20)
        let holding = frames(4, slow: 1, slowest: 20)
        #expect(!budget.holds(fewHitchesButSlow))
        #expect(!budget.holds(fastButHitching))
        #expect(budget.holds(holding))

        var runs = [fastButHitching, holding].makeIterator()
        let kept = bestRun(of: 3, within: budget) { runs.next() ?? frames(0) }
        #expect(kept.p95 == holding.p95 && kept.hitchRate == holding.hitchRate)
    }

    @Test func theClosestRunMissesItsWorstBoundTheLeast() {
        let budget = FrameBudget(p95: 8, p99: 10, hitchRate: 0.02)
        // Its 99th percentile misses by half; the other run misses its hitches four times over.
        let slowTail = frames(5, slow: 2, slowest: 15)
        let hitching = frames(5, slow: 8, slowest: 9)
        #expect(budget.overrun(slowTail) < budget.overrun(hitching))

        var runs = [hitching, slowTail].makeIterator()
        let kept = bestRun(of: 2, within: budget) { runs.next() ?? frames(0) }
        #expect(kept.p99 == slowTail.p99)
    }

    @Test func aBoundLeftOutHoldsWhateverTheFrames() {
        #expect(FrameBudget(p95: 10).holds(frames(5, slow: 4, slowest: 100)))
        #expect(FrameBudget().holds(frames(100)))
        #expect(FrameBudget().overrun(frames(100)) == 0)
    }

    @Test func aWorkHoldsUnderItsBound() {
        let budget = WorkBudget(.milliseconds(450))
        #expect(budget.holds(.milliseconds(449)))
        #expect(!budget.holds(.milliseconds(450)))
        #expect(budget.overrun(.milliseconds(900)) == 2)
    }
}
