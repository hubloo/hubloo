import Testing

@testable import DesignSystem

@Suite struct MetricsTests {
    @Test func spacingsGrow() {
        let scale = [Spacing.xxs, Spacing.xs, Spacing.s, Spacing.m, Spacing.l, Spacing.xl]
        #expect(scale == scale.sorted())
    }

    @Test func radiiGrow() {
        #expect(Radius.small < Radius.card)
        #expect(Radius.card < Radius.pill)
    }
}
