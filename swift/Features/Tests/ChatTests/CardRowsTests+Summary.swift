import DesignSystem
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The summary card of a completed session: its body mapped onto the design system, its images
/// taken from the assets of the card as they arrive.
extension CardRowsTests {
    /// A card of `complete_session` holding every part, its image the asset ast_shot.
    static let summary = Hubloo_V1_Card.with {
        $0.cardID = "crd_4"
        $0.toolName = "complete_session"
        $0.title = "Session complete"
        $0.fallbackText = "Fixed the login redirect.\n3 files changed, +40 -2"
        $0.symbol = "flag.checkered"
        $0.state = .shown
        $0.assets = [
            .with {
                $0.assetID = "ast_shot"
                $0.mediaType = "image/png"
                $0.width = 1600
                $0.height = 1000
            }
        ]
        $0.summary = .with {
            $0.summary = "Fixed the login redirect."
            $0.changes = .with {
                $0.files = 3
                $0.added = 40
                $0.removed = 2
            }
            $0.tests = .with {
                $0.passed = 120
                $0.failed = 1
            }
            $0.pullRequest = .with {
                $0.label = "#431"
                $0.url = "https://github.com/acme/app/pull/431"
            }
            $0.images = [
                .with {
                    $0.assetID = "ast_shot"
                    $0.caption = "The login page"
                },
                .with { $0.assetID = "ast_unknown" },
            ]
            $0.followUps = ["Watch the error rate"]
        }
    }

    @Test func aSummaryMapsItsBodyOntoTheDesignSystem() throws {
        let content = CardRows.summaryContent(Self.summary, assets: CardAssets())

        #expect(content.summary == "Fixed the login redirect.")
        #expect(content.changes == SummaryCardContent.Changes(files: 3, added: 40, removed: 2))
        #expect(content.tests == SummaryCardContent.Tests(passed: 120, failed: 1))
        #expect(content.pullRequest?.label == "#431")
        #expect(content.pullRequest?.url == URL(string: "https://github.com/acme/app/pull/431"))
        #expect(content.followUps == ["Watch the error rate"])
        #expect(content.images.count == 2)
        let shot = content.images[0]
        #expect(shot.image == nil && !shot.isMissing, "an image still to come")
        #expect(shot.aspect == 1.6, "the size the service measured")
        #expect(shot.caption == "The login page")
        #expect(content.images[1].isMissing && content.images[1].caption == nil, "an asset the card does not list")

        var bare = Self.summary
        bare.summary = .with { $0.summary = "Done." }
        let alone = CardRows.summaryContent(bare, assets: CardAssets())
        #expect(alone == SummaryCardContent(summary: "Done."), "nothing the call did not give")
        var unlinked = Self.summary
        unlinked.summary.pullRequest.url = ""
        #expect(CardRows.summaryContent(unlinked, assets: CardAssets()).pullRequest == nil)
    }

    @Test func aSummaryDrawsItsImagesAsTheyArrive() async throws {
        let card = Self.summary
        let ready = CardAssets(ready: ["ast_shot": try Self.png()], machineID: "m", sessionID: "ses_summary")
        let failed = CardAssets(failed: ["ast_shot"])

        // A row is laid out off the main thread, where an image that arrived decodes.
        let arrived = await Task.detached { CardRows.summaryContent(card, assets: ready) }.value
        let lost = CardRows.summaryContent(card, assets: failed)

        #expect(arrived.images[0].image != nil)
        #expect(lost.images[0].image == nil && lost.images[0].isMissing, "an image the chat could not fetch")
    }

    @Test func aSummaryCardDrawsItsBodyUnderTheTitleOfTheApp() {
        var renamed = Self.summary
        renamed.title = "Anything the service wrote"

        let laid = cardLayout(renamed)

        #expect(texts(laid).first == "Session complete", "the title the app words")
        #expect(texts(laid).contains("Fixed the login redirect."))
        #expect(texts(laid).contains("#431") && texts(laid).contains("Watch the error rate"))
        #expect(!texts(laid).contains(Self.summary.fallbackText), "the body, not the fallback")
        #expect(laid.spokenText.contains("120 passed and 1 failed"))
        let image = SummaryCardContent.imageCommand(0)
        #expect(laid.hits.map(\.action) == [.command(image)], "a summary asks nothing; its image that comes opens")
    }

    @Test func aClickOnAnImageShowsTheImagesOfTheCardInQuickLook() async {
        var card = Self.summary
        card.assets.append(.with { $0.assetID = "ast_after" })
        card.summary.images.append(.with { $0.assetID = "ast_after" })
        let shown = QuickLookCalls()
        let context = CardContext(quickLook: { ids, selected in shown.calls.append((ids, selected)) })
        var state = CardRowState()

        let third = await CardRows.perform(
            SummaryCardContent.imageCommand(2), entry: Self.entry(card), state: &state, context: context)
        let unknown = await CardRows.perform(
            SummaryCardContent.imageCommand(1), entry: Self.entry(card), state: &state, context: context)

        #expect(!third && !unknown && state == CardRowState(), "Quick Look leaves the state as it is")
        #expect(shown.calls.map(\.ids) == [["ast_shot", "ast_after"]], "the images the card lists, none for another")
        #expect(shown.calls.map(\.selected) == [1])
    }

    @Test func theFoldOfASummaryShowsItWholeThenCut() async {
        let entry = Self.entry(Self.summary)
        var state = CardRowState()

        let opened = await CardRows.perform(
            SummaryCardContent.foldCommand, entry: entry, state: &state, context: CardContext())
        let whole = state
        let closed = await CardRows.perform(
            SummaryCardContent.foldCommand, entry: entry, state: &state, context: CardContext())

        let other = await CardRows.perform("card/summary/other", entry: entry, state: &state, context: CardContext())

        #expect(opened && closed && !other)
        #expect(whole.element[CardRows.summaryShowsAll] != nil && state.element.isEmpty)
    }
}

/// QuickLookCalls keeps what a card asked Quick Look to show, in order.
@MainActor
private final class QuickLookCalls {
    var calls: [(ids: [String], selected: Int)] = []
}
