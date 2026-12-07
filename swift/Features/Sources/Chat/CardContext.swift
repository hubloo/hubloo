import DesignSystem
import Foundation
import Kit
import Synchronization

/// CardContext is what the element of a card works with besides the card and what the reader did
/// with it: the machine and the session of the card, the folder the agent works in and whether its
/// machine is this Mac, the assets of the card fetched so far, and the two ways to answer the agent.
/// The chat makes one for each card row (`ChatModel.cardContext(for:)`) and hands it to every seam
/// of the element, its layout, its hosted view, its answer and its commands, so an element never
/// reaches into the chat nor edits it.
///
/// Two contexts are the same when their values and their assets are: the row of a card is laid out
/// again when its context changes, as when an asset arrives. Its senders are left out: they go
/// through the one path of the chat, which sends one answer of a card at a time, tells a refusal in
/// an alert, and says nothing when the card no longer waits, answered meanwhile.
public struct CardContext: Hashable, Sendable {
    public let machineID: String
    public let sessionID: String
    /// The folder the agent of the session works in, which the paths of a card are relative to, as
    /// the service resolves them: its worksite while the session holds one it has not let go, else
    /// the folder the user chose.
    public let folder: String
    /// Whether the machine of the session is this Mac, reached through its socket: a file or an app
    /// of the session opens on this Mac alone.
    public let isLocal: Bool
    /// The assets of the card fetched so far.
    public let assets: CardAssets
    private let senders: Senders

    /// The context of a card of the session sessionID on the machine machineID; answer and decline
    /// send what the element asks, a context of the gallery or of a test sending nowhere.
    public init(
        machineID: String = "", sessionID: String = "", folder: String = "", isLocal: Bool = false,
        assets: CardAssets = CardAssets(),
        answer: @escaping @MainActor @Sendable (Hubloo_V1_CardAnswer) async -> Void = { _ in },
        decline: @escaping @MainActor @Sendable (_ comment: String) async -> Void = { _ in }
    ) {
        self.machineID = machineID
        self.sessionID = sessionID
        self.folder = folder
        self.isLocal = isLocal
        self.assets = assets
        senders = Senders(answer: answer, decline: decline)
    }

    /// Answers the question of the card with answer.
    @MainActor
    public func answer(_ answer: Hubloo_V1_CardAnswer) async {
        await senders.answer(answer)
    }

    /// Declines the question of the card, comment saying why, empty for no reason.
    @MainActor
    public func decline(comment: String = "") async {
        await senders.decline(comment)
    }

    /// The senders of a context, which two contexts never tell apart.
    private struct Senders: Hashable, Sendable {
        let answer: @MainActor @Sendable (Hubloo_V1_CardAnswer) async -> Void
        let decline: @MainActor @Sendable (String) async -> Void

        static func == (lhs: Senders, rhs: Senders) -> Bool { true }
        func hash(into hasher: inout Hasher) {}
    }
}

/// CardAssets is what the chat fetched so far of the assets a card lists (`card.assets`), by their
/// ids: each is fetched once through the store, which keeps it on disk, as its row first comes,
/// and the row is laid out again as it arrives. A layout reads it on any thread: an image decodes
/// at the size it is drawn, once, kept by `RowImages` under its machine, its session and its id.
/// A hosted view reads the bytes, as a player or Quick Look needs them.
public struct CardAssets: Hashable, Sendable {
    /// The ids of the assets fetched.
    public let ready: Set<String>
    /// The ids of the assets the chat could not fetch: the element draws them missing rather than
    /// to come.
    public let failed: Set<String>
    private let machineID: String
    private let sessionID: String
    private let bytes: CardAssetBytes

    /// The assets of a card of the session sessionID on the machine machineID, those given ready,
    /// as the gallery and the tests hold them.
    public init(
        ready: [String: Data] = [:], failed: Set<String> = [], machineID: String = "", sessionID: String = ""
    ) {
        let bytes = CardAssetBytes()
        for (assetID, data) in ready { bytes.keep(data, for: assetID) }
        self.init(ready: Set(ready.keys), failed: failed, machineID: machineID, sessionID: sessionID, bytes: bytes)
    }

    init(ready: Set<String>, failed: Set<String>, machineID: String, sessionID: String, bytes: CardAssetBytes) {
        self.ready = ready
        self.failed = failed
        self.machineID = machineID
        self.sessionID = sessionID
        self.bytes = bytes
    }

    /// The bytes of the asset assetID, nil until it is ready.
    public func data(_ assetID: String) -> Data? {
        guard ready.contains(assetID) else { return nil }
        return bytes.data(for: assetID)
    }

    /// The image of the asset assetID decoded at most maxPixelSize on its long edge, which a layout
    /// gives up to twice the box it draws it in; nil until it is ready, or when it is no image.
    public func image(_ assetID: String, maxPixelSize: Int) -> RowImage? {
        guard let data = data(assetID) else { return nil }
        return RowImages.shared.image(
            for: "card-asset/\(machineID)/\(sessionID)/\(assetID)", data: data, maxPixelSize: maxPixelSize)
    }

    public static func == (lhs: CardAssets, rhs: CardAssets) -> Bool {
        lhs.ready == rhs.ready && lhs.failed == rhs.failed && lhs.machineID == rhs.machineID
            && lhs.sessionID == rhs.sessionID
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ready)
        hasher.combine(failed)
        hasher.combine(machineID)
        hasher.combine(sessionID)
    }
}

/// CardAssetBytes holds the bytes of the assets a chat fetched, by their ids, for the layouts of
/// every thread and the views it hosts, as long as the chat is open.
final class CardAssetBytes: Sendable {
    private let held = Mutex<[String: Data]>([:])

    func keep(_ data: Data, for assetID: String) {
        held.withLock { $0[assetID] = data }
    }

    func data(for assetID: String) -> Data? {
        held.withLock { $0[assetID] }
    }
}
