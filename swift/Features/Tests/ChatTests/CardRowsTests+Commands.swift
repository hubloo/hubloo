import AppKit
import DesignSystem
import FeatureCore
import FeatureTesting
import Foundation
import Testing

@testable import Chat
@testable import Kit

/// The commands of the cards: those of the chrome the chat sends to the service, the one path every
/// element answers through, and the context each card works with.
extension CardRowsTests {
    @Test func answeringAnApprovalSendsTheApprovalAnswer() async {
        let (model, _) = model()

        await model.perform(card: CardCommand.answer, on: Self.entry(Self.approval))

        #expect(commands.cards == [.answer(cardID: "crd_1", answer: .with { $0.approval = .init() })])
    }

    @Test func declineSendsTheDecline() async {
        let (model, _) = model()

        await model.perform(card: CardCommand.decline, on: Self.entry(Self.approval))

        #expect(commands.cards == [.decline(cardID: "crd_1", comment: "")])
    }

    @Test func aDeclineThatAsksWhySendsTheReasonTheUserGives() async throws {
        let laid = cardLayout(Self.approval)
        let refuse = try #require(hit(CardCommand.declineWithReason, in: laid), "the approval asks why")
        #expect(refuse.label == "Refuse…")
        let (model, _) = model()
        let entry = Self.entry(Self.approval)

        await model.perform(card: CardCommand.declineWithReason, on: entry)
        let asked = try #require(model.pendingDecline)
        #expect(asked.title == "Push the branch?")
        model.cancelDecline()
        #expect(model.pendingDecline == nil)
        #expect(commands.cards.isEmpty, "a sheet closed declines nothing")

        await model.perform(card: CardCommand.declineWithReason, on: entry)
        await model.confirmDecline(try #require(model.pendingDecline), comment: "  wait for QA \n")

        #expect(commands.cards == [.decline(cardID: "crd_1", comment: "wait for QA")])
        #expect(model.pendingDecline == nil)
    }

    @Test func anActionSendsItsMessageOnceTheUserConfirmsIt() async throws {
        let (model, _) = model()
        let entry = Self.entry(Self.migration)

        await model.perform(card: CardCommand.act("pause"), on: entry)
        await model.perform(card: CardCommand.act("drop"), on: entry)

        #expect(commands.cards == [.act(cardID: "crd_2", actionID: "pause")], "a confirm waits for the user")
        let asked = try #require(model.pendingCardAction)
        let confirmation = Confirmation("Drop the table users?", action: "Drop the table", isDestructive: true)
        #expect(asked.confirmation == confirmation)
        await model.confirmCardAction(asked)
        #expect(commands.cards.last == .act(cardID: "crd_2", actionID: "drop"))
        #expect(model.pendingCardAction == nil)
    }

    @Test func aCommandTheChromeDoesNotKnowChangesNothing() async {
        let (model, _) = model()

        await model.perform(card: "card/header/0", on: Self.entry(Self.approval))
        await model.perform(card: CardCommand.act("unknown"), on: Self.entry(Self.migration))

        #expect(commands.cards.isEmpty)
        #expect(model.cardState("itm_1") == CardRowState())
    }

    @Test func aSecondClickWhileTheAnswerGoesSendsNothing() async {
        let (model, _) = model()
        let entry = Self.entry(Self.approval)
        commands.holdsNextCard = true

        let first = Task { await model.perform(card: CardCommand.answer, on: entry) }
        await eventually("the answer goes") { commands.cards.count == 1 }
        await model.perform(card: CardCommand.answer, on: entry)
        await model.perform(card: CardCommand.decline, on: entry)
        #expect(commands.cards.count == 1, "the card already answers")

        commands.releaseCards()
        await first.value
        await model.perform(card: CardCommand.decline, on: entry)
        #expect(commands.cards.last == .decline(cardID: "crd_1", comment: ""), "the answer went, the card is free")
    }

    @Test func anAnswerToACardThatNoLongerWaitsSaysNothing() async {
        let (model, _) = model()
        let entry = Self.entry(Self.approval)

        commands.cardFailure = APIError(status: 409, code: "CARD_NOT_WAITING", message: "")
        await model.perform(card: CardCommand.answer, on: entry)
        #expect(model.failure == nil, "the card shows it was answered meanwhile")

        commands.cardFailure = APIError(status: 503, code: "UNAVAILABLE", message: "")
        await model.perform(card: CardCommand.answer, on: entry)
        #expect(model.failure == ChatModel.answerRefused)
    }

    @Test func anElementAnswersThroughTheOnePathOfTheChat() async {
        let (model, _) = model()
        let context = model.cardContext(for: Self.entry(Self.approval))

        await context.answer(.with { $0.text = "yes" })
        await context.decline(comment: "no")
        #expect(
            commands.cards == [
                .answer(cardID: "crd_1", answer: .with { $0.text = "yes" }), .decline(cardID: "crd_1", comment: "no"),
            ])

        commands.cardFailure = APIError(status: 503, code: "UNAVAILABLE", message: "")
        await context.answer(.with { $0.text = "yes" })
        #expect(model.failure == ChatModel.answerRefused, "a refusal shows the alert of the chat")
    }

    @Test func theContextOfACardNamesItsMachineItsSessionAndItsFolder() throws {
        let (model, _) = model()

        let context = model.cardContext(for: Self.entry(Self.approval))

        #expect(context.machineID == "m")
        #expect(context.sessionID == ChatPreviewData.sessionID)
        #expect(context.folder == "/repo")
        #expect(!context.isLocal, "a machine of the store reached through no socket of this Mac")
        #expect(context.assets.ready.isEmpty && context.assets.failed.isEmpty)
    }

    @Test func theFolderOfACardIsTheWorksiteItsSessionHoldsElseTheFolderTheUserChose() throws {
        let (model, store) = model()
        let entry = Self.entry(Self.approval)
        var session = try #require(store.session(ChatPreviewData.sessionID))

        session.worksite = .with {
            $0.name = "cards"
            $0.dir = "/sites/cards"
        }
        store.apply(session, from: "m", live: true)
        #expect(model.cardContext(for: entry).folder == "/sites/cards", "the worksite the agent works in")

        session.worksite.released = true
        store.apply(session, from: "m", live: true)
        #expect(model.cardContext(for: entry).folder == "/repo", "a worksite let go leaves the folder the user chose")
    }

    @Test func theAssetsOfACardComeToItsRowAsTheyArrive() async throws {
        var shot = Self.migration
        shot.assets = [
            .with {
                $0.assetID = "ast_1"
                $0.mediaType = "image/png"
            },
            .with { $0.assetID = "ast_2" },
        ]
        var builder = ItemBuilder()
        builder.card(shot)
        let (model, _) = model(builder.items)
        let fetches = AssetFetches()
        model.fetchAsset = { try await fetches.fetch($0, $1) }
        let controller = controller(of: model)
        let shown = try #require(controller.infos["itm_1"]?.state.cardContext.assets)
        #expect(shown.data("ast_1") == nil, "the image is still on its way")

        await eventually("the asset that cannot come is told") {
            controller.infos["itm_1"]?.state.cardContext.assets.failed == ["ast_2"]
        }
        fetches.release()
        await eventually("the image arrives in the row") {
            controller.infos["itm_1"]?.state.cardContext.assets.ready == ["ast_1"]
        }

        let assets = try #require(controller.infos["itm_1"]?.state.cardContext.assets)
        #expect(assets.data("ast_1") == (try Self.png()), "a hosted view reads the bytes")
        #expect(assets.image("ast_1", maxPixelSize: 8) != nil, "a layout draws the image")
        #expect(assets.data("ast_2") == nil)
        controller.reset()
        controller.apply()
        #expect(fetches.asked.sorted() == ["ast_1", "ast_2"], "each asset is fetched once")
        #expect(fetches.sessions == [ChatPreviewData.sessionID])
    }

    /// The bytes of a small image.
    static func png() throws -> Data {
        let bitmap = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 4, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }
}

/// AssetFetches stands for the store fetching the assets of the cards: the image waits for
/// `release()`, ast_2 is refused at once.
@MainActor
final class AssetFetches {
    private(set) var asked: [String] = []
    private(set) var sessions: Set<String> = []
    private var isHeld = true
    private var held: [CheckedContinuation<Void, Never>] = []

    func fetch(_ sessionID: String, _ assetID: String) async throws -> Data {
        asked.append(assetID)
        sessions.insert(sessionID)
        if assetID == "ast_2" { throw APIError(status: 404, code: "NOT_FOUND", message: "") }
        if isHeld { await withCheckedContinuation { held.append($0) } }
        return try CardRowsTests.png()
    }

    func release() {
        isHeld = false
        for waiting in held { waiting.resume() }
        held = []
    }
}
