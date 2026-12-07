import DesignSystem
import Foundation
import SwiftProtobuf
import Testing

@testable import Chat
@testable import Kit

/// The recording card: its video drawn while it comes or once it failed, its chapters, and the
/// commands that host its player and play it from a chapter.
extension CardRowsTests {
    /// A card of `show_recording` showing the screen of a phone, with three chapters.
    static let signup = Hubloo_V1_Card.with {
        $0.cardID = "crd_5"
        $0.toolName = "show_recording"
        $0.title = "Signup flow"
        $0.fallbackText = "signup.mov\n0:03 Code sent\n0:09 The code expired"
        $0.symbol = "film"
        $0.state = .shown
        $0.assets = [
            .with {
                $0.assetID = "ast_1"
                $0.mediaType = "video/quicktime"
                $0.name = "signup.mov"
            }
        ]
        $0.recording = .with {
            $0.assetID = "ast_1"
            $0.chapters = [(0, "Form"), (3.2, "Code sent"), (9.8, "The code expired")].map { chapter in
                .with {
                    $0.at = Google_Protobuf_Duration(timeInterval: chapter.0)
                    $0.label = chapter.1
                }
            }
        }
    }

    func recordingLayout(
        _ card: Hubloo_V1_Card, state: CardRowState = CardRowState(), context: CardContext = CardContext()
    ) -> RowLayout {
        CardRows.layout(Self.entry(card), state: state, context: context, width: 500, locale: Self.english)
    }

    @Test func aRecordingKeepsTheRoomOfItsVideoAndListsItsChapters() throws {
        let laid = recordingLayout(Self.signup)

        #expect(texts(laid) == ["Signup flow", "0:00", "Form", "0:03", "Code sent", "0:09", "The code expired"])
        #expect(!texts(laid).contains(Self.signup.fallbackText), "the video and its chapters, not the fallback")
        let chapters = (0..<3).map { ConversationLayouts.recordingChapterCommand($0) }
        #expect(laid.hits.map(\.action) == chapters.map { .command($0) }, "nothing to play before the video comes")
        #expect(laid.items.contains { if case .spinner = $0 { true } else { false } })
        #expect(laid.spokenText.hasPrefix("Signup flow\nVideo\n"))

        // A phone recording keeps the room of its shape, which the service may tell.
        var phone = Self.signup
        phone.assets[0].width = 1170
        phone.assets[0].height = 2532
        let tall = recordingLayout(phone)
        #expect(tall.height > laid.height)
    }

    @Test func aRecordingWithoutItsVideoSaysSoOrFallsBack() {
        let failed = CardContext(assets: CardAssets(failed: ["ast_1"]))
        let missing = recordingLayout(Self.signup, context: failed)
        #expect(texts(missing).contains("Couldn’t load the video."))
        #expect(!missing.items.contains { if case .spinner = $0 { true } else { false } })

        var unnamed = Self.signup
        unnamed.assets = []
        #expect(CardRows.recordingAsset(unnamed) == nil)
        #expect(texts(recordingLayout(unnamed)).contains(Self.signup.fallbackText), "an asset the card does not list")
        unnamed.recording.assetID = ""
        #expect(CardRows.recordingAsset(unnamed) == nil)
        #expect(CardRows.recordingAsset(Self.signup)?.name == "signup.mov")
    }

    @Test func aChapterOfARecordingHostsThePlayerAndPlaysFromItsStart() async {
        let entry = Self.entry(Self.signup)
        var state = CardRowState()

        #expect(CardRows.recordingSeek(entry, state: state) == nil)
        let first = await CardRows.perform(
            ConversationLayouts.recordingChapterCommand(2), entry: entry, state: &state, context: CardContext())
        #expect(first && state.isActive)
        #expect(CardRows.recordingSeek(entry, state: state) == RecordingPlayer.Seek(start: 9.8, count: 1))
        _ = await CardRows.perform(
            ConversationLayouts.recordingChapterCommand(2), entry: entry, state: &state, context: CardContext())
        #expect(
            CardRows.recordingSeek(entry, state: state) == RecordingPlayer.Seek(start: 9.8, count: 2),
            "the same chapter twice plays from its start twice")

        let before = state
        for command in [ConversationLayouts.recordingChapterCommand(3), "card/recording/chapter/x", CardCommand.open] {
            #expect(await !CardRows.perform(command, entry: entry, state: &state, context: CardContext()), "\(command)")
        }
        #expect(state == before)

        for count in ["1", "2"] {
            #expect(
                await CardRows.perform(
                    CardRows.recordingPosterRead, entry: entry, state: &state, context: CardContext()))
            #expect(state.element["posters"] == count, "each frame read lays the card out again")
        }
        #expect(await !CardRows.perform(CardKey.digit(1), entry: entry, state: &state, context: CardContext()))
    }

    @Test func aRecordingReadsItsFirstFrameFromTheFileOfItsAssetOnceItIsFetched() async {
        let events = AsyncStream.makeStream(of: String.self)
        let context = CardContext(
            machineID: "m", sessionID: "ses_\(UUID().uuidString)",
            assets: CardAssets(ready: ["ast_1": Data("not a movie".utf8)]),
            perform: { events.continuation.yield($0) },
            file: { assetID in
                events.continuation.yield("file \(assetID)")
                return nil
            })

        let coming = recordingLayout(Self.signup, context: context)

        #expect(coming.items.contains { if case .spinner = $0 { true } else { false } })
        var seen = events.stream.makeAsyncIterator()
        #expect(await seen.next() == "file ast_1")
        #expect(await seen.next() == CardRows.recordingPosterRead, "the read lays the card out again")
        let missing = recordingLayout(Self.signup, context: context)
        #expect(texts(missing).contains("Couldn’t load the video."), "a video whose file does not come")
    }

    @Test func aRecordingHostsNoPlayerBeforeItsFirstFrameAndSendsNoAnswer() {
        let entry = Self.entry(Self.signup)
        let active = CardRowState(isActive: true)

        #expect(CardRows.hostedView(entry, state: active, context: CardContext()) == nil)
        #expect(CardRows.answer(for: entry, state: active, context: CardContext()) == nil)
        let laid = recordingLayout(Self.signup, state: active)
        #expect(laid.slots.isEmpty, "no slot until the video is read")
        #expect(
            CardRows.recordingKey("ast_1", context: CardContext(machineID: "m", sessionID: "s"))
                == "card-recording/m/s/ast_1")
    }
}
