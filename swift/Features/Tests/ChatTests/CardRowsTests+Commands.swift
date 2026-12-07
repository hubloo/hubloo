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
        let drop = Task { await model.perform(card: CardCommand.act("drop"), on: entry) }
        await eventually("the card asks the user") { model.pendingCardConfirmation != nil }

        #expect(commands.cards == [.act(cardID: "crd_2", actionID: "pause")], "a confirm waits for the user")
        let asked = try #require(model.pendingCardConfirmation)
        let confirmation = Confirmation("Drop the table users?", action: "Drop the table", isDestructive: true)
        #expect(asked.confirmation == confirmation)
        model.answer(asked, confirmed: true)
        await drop.value
        #expect(commands.cards.last == .act(cardID: "crd_2", actionID: "drop"))
        #expect(model.pendingCardConfirmation == nil)

        let again = Task { await model.perform(card: CardCommand.act("drop"), on: entry) }
        await eventually("the card asks again") { model.pendingCardConfirmation != nil }
        model.closeConfirmation(try #require(model.pendingCardConfirmation))
        await again.value
        #expect(commands.cards.count == 2, "a sheet closed sends nothing")
        #expect(model.pendingCardConfirmation == nil)
    }

    @Test func anElementAsksTheUserInTheSheetOfTheChat() async throws {
        let (model, _) = model()
        let context = model.cardContext(for: Self.entry(Self.approval))
        let question = Confirmation("Open example.com?", action: "Open")

        let yes = Task { await context.confirm(question) }
        await eventually("the sheet asks") { model.pendingCardConfirmation != nil }
        #expect(model.pendingCardConfirmation?.confirmation == question)
        model.answer(try #require(model.pendingCardConfirmation), confirmed: true)
        #expect(await yes.value)

        let first = Task { await context.confirm(question) }
        await eventually("the sheet asks again") { model.pendingCardConfirmation != nil }
        let asked = model.pendingCardConfirmation
        let second = Task { await context.confirm(question) }
        await eventually("a second question takes the sheet") { model.pendingCardConfirmation != asked }
        #expect(await first.value == false, "a new question answers no to the one still open")

        model.close()
        #expect(await second.value == false, "the chat closing answers no")
        #expect(model.pendingCardConfirmation == nil)
    }

    @Test func anElementRunsACommandOfItsCardThroughItsContext() async {
        let (model, _) = model()
        let seen = ElementCommands()
        model.performElement = { command, _, state, _ in
            state.element["picked"] = command
            return seen.record(command)
        }
        let context = model.cardContext(for: Self.entry(Self.approval))

        await context.perform(CardCommand.open)
        #expect(model.cardState("itm_1").isOpen, "a command of the chrome")
        await context.perform("card/approval/pick")
        #expect(seen.commands == ["card/approval/pick"], "a command of the element reaches its perform")
        #expect(model.cardState("itm_1") == CardRowState(isOpen: true, element: ["picked": "card/approval/pick"]))
    }

    @Test func aCommandOfAnElementThatWaitsKeepsWhatTheReaderDidMeanwhile() async {
        let (model, _) = model()
        let entry = Self.entry(Self.migration)
        let gate = CardGate()
        model.performElement = { command, _, state, _ in
            if command == "card/shot/render" {
                await gate.wait()
                state.element["render"] = "done"
            } else {
                state.element["pick"] = "blue"
            }
            return true
        }

        let render = Task { await model.perform(card: "card/shot/render", on: entry) }
        await eventually("the render waits") { gate.isWaiting }
        await model.perform(card: "card/shot/pick", on: entry)
        await model.perform(card: CardCommand.open, on: entry)
        gate.open()
        await render.value

        #expect(model.cardState("itm_1") == CardRowState(isOpen: true, element: ["render": "done", "pick": "blue"]))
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
        #expect(context.readingSize == .medium)
        let large = model.cardContext(for: Self.entry(Self.approval), readingSize: .large)
        #expect(large.readingSize == .large)
        #expect(large != context, "a card is laid out again at another reading size")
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

    @Test func theRowOfACardFollowsTheReadingSizeOfTheConversation() {
        var builder = ItemBuilder()
        builder.card(Self.approval)
        let (model, _) = model(builder.items)
        let controller = controller(of: model)
        #expect(controller.infos["itm_1"]?.state.cardContext.readingSize == .medium)

        controller.configure(readingSize: .large, zoom: .actualSize, bottomInset: 0)

        #expect(controller.infos["itm_1"]?.state.cardContext.readingSize == .large)
    }

    @Test func aPathOfACardResolvesInItsFolderOnThisMacAlone() {
        let local = CardContext(folder: "/sites/cards", isLocal: true)

        #expect(local.worksiteFile("docs/a.md")?.path(percentEncoded: false) == "/sites/cards/docs/a.md")
        #expect(local.worksiteFile("docs/../a.md")?.path(percentEncoded: false) == "/sites/cards/a.md")
        #expect(local.worksiteFile("../cardsX/a.md") == nil, "a path that leaves the folder")
        #expect(local.worksiteFile("/etc/hosts") == nil, "an absolute path")
        #expect(local.worksiteFile("") == nil)
        #expect(CardContext(folder: "/sites/cards").worksiteFile("docs/a.md") == nil, "a session of another machine")
        #expect(CardContext(isLocal: true).worksiteFile("docs/a.md") == nil, "a session without a folder")
    }

    @Test func anElementGetsAFileOfAnAssetAndShowsAssetsInQuickLook() async {
        var shot = Self.migration
        shot.assets = ["ast_1", "ast_2", "ast_3"].map { id in .with { $0.assetID = id } }
        let (model, _) = model()
        model.fetchAsset = { _, _ in throw CancellationError() }
        model.fetchAssetFile = { _, asset in
            if asset.assetID == "ast_2" { throw APIError(status: 404, code: "NOT_FOUND", message: "") }
            return URL(filePath: "/open/\(asset.assetID)")
        }
        var shown: [[URL]] = []
        var selected: [Int] = []
        model.showQuickLook = { files, first in
            shown.append(files)
            selected.append(first)
        }
        let context = model.cardContext(for: Self.entry(shot))

        #expect(await context.file("ast_1") == URL(filePath: "/open/ast_1"))
        #expect(await context.file("ast_2") == nil, "an asset the store cannot write")
        #expect(await context.file("ast_9") == nil, "an asset the card does not list")

        await context.quickLook(["ast_1", "ast_2", "ast_3"], selected: 2)
        await context.quickLook(["ast_1", "ast_2", "ast_3"], selected: 1)
        await context.quickLook(["ast_2"], selected: 0)

        let files = [URL(filePath: "/open/ast_1"), URL(filePath: "/open/ast_3")]
        #expect(shown == [files, files], "the asset that cannot be written is left out, and nothing shows for none")
        #expect(selected == [1, 0], "the one before a selected asset left out shows first")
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
        #expect(shown.image("ast_1", maxPixelSize: 8) == nil, "a layout asks for it at the size it draws it")

        await eventually("the asset that cannot come is told") {
            controller.infos["itm_1"]?.state.cardContext.assets.failed == ["ast_2"]
        }
        fetches.release()
        await eventually("the image arrives in the row") {
            controller.infos["itm_1"]?.state.cardContext.assets.ready == ["ast_1"]
        }

        let assets = try #require(controller.infos["itm_1"]?.state.cardContext.assets)
        #expect(assets.data("ast_1") == (try Self.png()), "a hosted view reads the bytes")
        #expect(assets.image("ast_1", maxPixelSize: 8) != nil, "decoded as it arrived, before its row was laid out")
        #expect(assets.data("ast_2") == nil)
        #expect(assets.image("ast_1", maxPixelSize: 6) == nil, "the main thread never decodes")
        await eventually("the image decoded away from the main thread lays the row out again") {
            controller.infos["itm_1"]?.state.cardContext.assets != assets
        }
        let again = try #require(controller.infos["itm_1"]?.state.cardContext.assets)
        #expect(again.image("ast_1", maxPixelSize: 6) != nil)
        controller.reset()
        controller.apply()
        #expect(fetches.asked.sorted() == ["ast_1", "ast_2"], "each asset is fetched once")
        #expect(fetches.sessions == [ChatPreviewData.sessionID])
        model.close()
    }

    @Test func anAssetThatCouldNotComeIsFetchedAgainOnceItsMachineIsBack() async throws {
        var shot = Self.migration
        shot.assets = [.with { $0.assetID = "ast_2" }]
        var builder = ItemBuilder()
        builder.card(shot)
        let (model, store) = model(builder.items)
        let fetches = AssetFetches()
        model.fetchAsset = { try await fetches.fetch($0, $1) }
        let controller = controller(of: model)
        await eventually("the asset that cannot come is told") {
            controller.infos["itm_1"]?.state.cardContext.assets.failed == ["ast_2"]
        }

        store.apply(.state(.live), from: "m")

        await eventually("the asset is asked again") { fetches.asked == ["ast_2", "ast_2"] }
        model.close()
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
