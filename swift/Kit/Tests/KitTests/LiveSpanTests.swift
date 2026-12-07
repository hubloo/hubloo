import Testing

@testable import Kit

@Suite struct LiveSpanTests {
    @Test func growsWithTheDeltasThatFollowIt() throws {
        var span = try #require(LiveSpan("Hel", at: 0, held: 0))

        let grew = span.append("lo", at: 3)
        #expect(grew)

        #expect(span.shown == "Hello")
    }

    @Test func dropsADeltaItHolds() throws {
        var span = try #require(LiveSpan("Hello", at: 0, held: 0))

        let grew = span.append("ell", at: 1)
        #expect(!grew)

        #expect(span.shown == "Hello")
    }

    @Test func keepsWhatADeltaBringsPastItsEnd() throws {
        var span = try #require(LiveSpan("Hel", at: 0, held: 0))

        let grew = span.append("llo!", at: 2)
        #expect(grew)

        #expect(span.shown == "Hello!")
    }

    @Test func dropsADeltaPastItsEnd() throws {
        var span = try #require(LiveSpan("Hel", at: 0, held: 0))

        let grew = span.append("world", at: 6)
        #expect(!grew)

        #expect(span.shown == "Hel")
    }

    @Test func dropsADeltaThatStartsInsideACharacterOfIt() throws {
        var span = try #require(LiveSpan("é", at: 0, held: 0))

        let grew = span.append("éb", at: 1)
        #expect(!grew)

        #expect(span.shown == "é")
    }

    @Test func isNothingWhenTheTextHeldHoldsItAll() {
        #expect(LiveSpan("Hel", at: 0, held: 3) == nil)
        #expect(LiveSpan("Hel", at: 0, held: 5) == nil)
    }

    @Test func showsOnlyWhatFollowsTheTextHeld() throws {
        let span = try #require(LiveSpan("Hello", at: 0, held: 3))

        #expect(span.shown == "lo")
    }

    @Test func showsNothingWhileTextIsMissingBeforeIt() throws {
        var span = try #require(LiveSpan("lo", at: 3, held: 0))
        #expect(span.shown == nil)
        let grew = span.append(" world", at: 5)
        #expect(grew)
        #expect(span.shown == nil)

        let kept = span.hold(3)
        #expect(kept)

        #expect(span.shown == "lo world")
    }

    @Test func keepsWhatFollowsTheTextHeldAsItGrows() throws {
        var span = try #require(LiveSpan("Hello", at: 0, held: 0))

        let kept = span.hold(3)
        #expect(kept)
        #expect(span.shown == "lo")
        let grew = span.append("!", at: 5)
        #expect(grew)
        #expect(span.shown == "lo!")

        let keptOnceHeld = span.hold(6)
        #expect(!keptOnceHeld)
    }

    @Test func isNothingWhenTheTextHeldEndsInsideACharacterOfIt() throws {
        var span = try #require(LiveSpan("aé", at: 0, held: 0))

        let kept = span.hold(2)
        #expect(!kept)
    }
}
