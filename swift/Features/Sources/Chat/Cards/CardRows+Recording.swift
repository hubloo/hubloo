import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `show_recording` (`RecordingCard`), mapped onto the design system: its video drawn
/// as its first frame, read once from the file of the asset, its length in the header, and its
/// chapters under it. A click on the frame hosts the player in its slot; a click on a chapter plays
/// the video from there. It sends no answer.
extension CardRows {
    /// The command that lays the card out again once the first frame of its video is read.
    static let recordingPosterRead = "card/recording/poster"

    /// The recording card laid out at width, in the state the reader left it in; its fallback when
    /// it names no asset of the card.
    static func recording(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        guard let asset = recordingAsset(entry.card) else {
            return fallback(entry, state: state, width: width, locale: locale)
        }
        let content = RecordingCardContent(
            entryID: entry.id, video: recordingVideo(asset, context: context), isPlaying: state.isActive,
            chapters: entry.card.recording.chapters.map {
                RecordingCardContent.Chapter(start: $0.at.timeInterval, label: $0.label)
            })
        return ConversationLayouts.card(
            header: header(entry, default: .recording, tag: ConversationLayouts.recordingTag(content, locale: locale)),
            state: displayState(entry, locale: locale), isOpen: state.isOpen, footer: actionsFooter(entry),
            width: width, locale: locale
        ) { ConversationLayouts.recordingBody(content, width: $0, locale: locale) }
    }

    /// The asset of the video of a card, nil when it names none of the assets the card lists.
    static func recordingAsset(_ card: Hubloo_V1_Card) -> Hubloo_V1_CardAsset? {
        let assetID = card.recording.assetID
        guard !assetID.isEmpty else { return nil }
        return card.assets.first { $0.assetID == assetID }
    }

    /// Where the video of a card stands: missing when the chat could not fetch it or it is no movie
    /// the Mac reads, its first frame once read, and coming meanwhile, its frame read as soon as its
    /// file is there, which lays the card out again.
    static func recordingVideo(_ asset: Hubloo_V1_CardAsset, context: CardContext) -> RecordingCardContent.Video {
        let key = recordingKey(asset.assetID, context: context)
        let posters = RecordingPosters.shared
        if context.assets.failed.contains(asset.assetID) || posters.hasFailed(key) { return .missing }
        if let poster = posters.poster(for: key) { return .ready(poster) }
        if let url = recordingFile(asset.assetID, context: context) {
            posters.read(url, key: key) { await recordingLayOutAgain(context) }
        }
        let aspect = asset.width > 0 && asset.height > 0 ? CGFloat(asset.width) / CGFloat(asset.height) : nil
        return .loading(aspect: aspect)
    }

    /// The key the first frame of a video is kept by: its machine, its session and its asset.
    static func recordingKey(_ assetID: String, context: CardContext) -> String {
        "card-recording/\(context.machineID)/\(context.sessionID)/\(assetID)"
    }

    /// The file of the video of an asset, which the player and the first frame read, nil until the
    /// chat holds it. The context gives no file of an asset yet: the card waits on its video.
    static func recordingFile(_ assetID: String, context: CardContext) -> URL? {
        nil
    }

    /// Has the chat lay the card of context out again, as the first frame of its video is read. The
    /// context lays no card out again yet.
    static func recordingLayOutAgain(_ context: CardContext) async {}

    /// The chapter the reader chose last, and how many they chose, nil before the first.
    static func recordingSeek(_ entry: CardEntry, state: CardRowState) -> RecordingPlayer.Seek? {
        let chapters = entry.card.recording.chapters
        guard let index = state.element["chapter"].flatMap(Int.init), chapters.indices.contains(index) else {
            return nil
        }
        return RecordingPlayer.Seek(
            start: chapters[index].at.timeInterval, count: state.element["seeks"].flatMap(Int.init) ?? 0)
    }

    /// The player the recording card hosts in its slot once the reader played it, nil until its
    /// video is there.
    @MainActor
    static func recordingView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        guard state.isActive, let asset = recordingAsset(entry.card),
            let url = recordingFile(asset.assetID, context: context)
        else { return nil }
        let poster = RecordingPosters.shared.poster(for: recordingKey(asset.assetID, context: context))
        return AnyView(RecordingPlayer(url: url, poster: poster?.image, seek: recordingSeek(entry, state: state)))
    }

    /// The answer the recording card sends: none.
    static func recordingAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Runs a command of the recording card: a chapter hosts the player and plays the video from
    /// its start, counted so the same chapter chosen again plays from there again; the first frame
    /// read lays the card out again.
    @MainActor
    static func performRecording(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        if command == recordingPosterRead {
            state.element["poster"] = "read"
            return true
        }
        guard let index = ConversationLayouts.recordingChapter(of: command),
            entry.card.recording.chapters.indices.contains(index)
        else { return false }
        state.isActive = true
        state.element["chapter"] = String(index)
        state.element["seeks"] = String((state.element["seeks"].flatMap(Int.init) ?? 0) + 1)
        return true
    }
}
