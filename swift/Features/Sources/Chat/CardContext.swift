import DesignSystem
import Foundation
import Kit
import Synchronization

/// CardContext is what the element of a card works with besides the card and what the reader did
/// with it: the machine and the session of the card, the folder the agent works in and whether its
/// machine is this Mac, the reading size, the assets of the card fetched so far, and the ways back
/// into the chat: answer, decline, run a command of the card, ask the user, write an asset to a file
/// and show assets in Quick Look. The chat makes one for each card row
/// (`ChatModel.cardContext(for:readingSize:)`) and hands it to every seam of the element, its
/// layout, its hosted view, its answer and its commands, so an element never reaches into the chat
/// nor edits it.
///
/// Two contexts are the same when their values and their assets are: the row of a card is laid out
/// again when its context changes, as when an asset arrives or the reading size changes. Its senders
/// are left out: they go through the one path of the chat, which sends one answer of a card at a
/// time, tells a refusal in an alert, and says nothing when the card no longer waits, answered
/// meanwhile.
public struct CardContext: Hashable, Sendable {
    public let machineID: String
    public let sessionID: String
    /// The folder the agent of the session works in, which the paths of a card are relative to, as
    /// the service resolves them: its worksite while the session holds one it has not let go, else
    /// the folder the user chose. `worksiteFile(_:)` resolves a path in it.
    public let folder: String
    /// Whether the machine of the session is this Mac, reached through its socket: a file or an app
    /// of the session opens on this Mac alone.
    public let isLocal: Bool
    /// The assets of the card fetched so far.
    public let assets: CardAssets
    /// The reading size of the conversation, which its text follows: a hosted element sizes its slot
    /// from it, as its view grows with it (`.environment(\.readingSize)`), and a drawn one lays its
    /// Markdown out at it.
    public let readingSize: ReadingSize
    private let senders: Senders

    /// The context of a card of the session sessionID on the machine machineID; each sender does what
    /// its method says, a context of the gallery or of a test doing nothing.
    public init(
        machineID: String = "", sessionID: String = "", folder: String = "", isLocal: Bool = false,
        assets: CardAssets = CardAssets(), readingSize: ReadingSize = .medium,
        answer: @escaping @MainActor @Sendable (Hubloo_V1_CardAnswer) async -> Void = { _ in },
        decline: @escaping @MainActor @Sendable (_ comment: String) async -> Void = { _ in },
        perform: @escaping @MainActor @Sendable (_ command: String) async -> Void = { _ in },
        file: @escaping @MainActor @Sendable (_ assetID: String) async -> URL? = { _ in nil },
        quickLook: @escaping @MainActor @Sendable ([String], Int) async -> Void = { _, _ in },
        confirm: @escaping @MainActor @Sendable (Confirmation) async -> Bool = { _ in false }
    ) {
        self.machineID = machineID
        self.sessionID = sessionID
        self.folder = folder
        self.isLocal = isLocal
        self.assets = assets
        self.readingSize = readingSize
        senders = Senders(
            answer: answer, decline: decline, perform: perform, file: file, quickLook: quickLook, confirm: confirm)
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

    /// Runs command on the card, as a click on a hit of its layout would: a command of the chrome
    /// (`CardCommand.open`), or one of the element's own, which reaches its `perform<Element>`. This
    /// is the way back into the chat of what a card does outside a click: a view it hosts writes what
    /// the reader did into `state.element` by a command its perform stores there, so the answer the
    /// chrome's footer sends reads it, and work that ends later, a poster frame or a render, ends with
    /// a command that marks it done, which lays the row out again.
    ///
    ///     Task { await context.perform("card/form/value/0/blue") }   // as the reader picks blue
    @MainActor
    public func perform(_ command: String) async {
        await senders.perform(command)
    }

    /// A file holding the asset assetID of the card in clear, for a viewer that reads only files, as
    /// a player (`AVPlayer(url:)`); nil when it cannot be written, as for an asset the card does not
    /// list. It is the one sanctioned copy of an asset in clear (`Store.assetFile`): never write one of
    /// your own. It stays until the chat closes.
    ///
    ///     if let url = await context.file("ast_1") { player.replaceCurrentItem(with: AVPlayerItem(url: url)) }
    @MainActor
    public func file(_ assetID: String) async -> URL? {
        await senders.file(assetID)
    }

    /// Shows the assets assetIDs of the card in Quick Look, the one at selected first, as a click on
    /// an image or a document does: the chat writes their files and holds the panel.
    ///
    ///     Task { await context.quickLook(images.map(\.assetID), selected: index) }
    @MainActor
    public func quickLook(_ assetIDs: [String], selected: Int) async {
        await senders.quickLook(assetIDs, selected)
    }

    /// Asks the user confirmation in the sheet of the chat, and returns whether they confirmed: before
    /// an element does what the reader may not expect, as opening an address that is not local. Its
    /// title, message and action are the app's words, never the agent's.
    ///
    ///     guard await context.confirm(Confirmation(title, action: open)) else { return }
    @MainActor
    public func confirm(_ confirmation: Confirmation) async -> Bool {
        await senders.confirm(confirmation)
    }

    /// The file at path, relative to the folder the agent works in, on this Mac; nil for a session of
    /// another machine, an absolute path, or a path that leaves the folder.
    public func worksiteFile(_ path: String) -> URL? {
        guard isLocal, !folder.isEmpty, !path.isEmpty, !path.hasPrefix("/") else { return nil }
        let root = URL(filePath: folder, directoryHint: .isDirectory).standardizedFileURL
        let file = root.appending(path: path).standardizedFileURL
        guard file.pathComponents.starts(with: root.pathComponents) else { return nil }
        return file
    }

    /// Opens the file at path of the worksite (`worksiteFile(_:)`) in its default app, or shows it
    /// selected in the Finder when it is a program, a script or an installer, which a card never runs
    /// (`SafeFile`): a chip says "Show in Finder" for such a file, whose `SafeFile.opens` is false.
    /// Returns false when there is no such file to open.
    ///
    ///     guard let url = context.worksiteFile(path) else { return }   // draw the chip
    ///     _ = context.openFile(path)                                  // on its click
    @MainActor
    @discardableResult
    public func openFile(_ path: String) -> Bool {
        guard let file = worksiteFile(path),
            FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        else { return false }
        SafeFile.open(file)
        return true
    }

    public static func == (lhs: CardContext, rhs: CardContext) -> Bool {
        lhs.machineID == rhs.machineID && lhs.sessionID == rhs.sessionID && lhs.folder == rhs.folder
            && lhs.isLocal == rhs.isLocal && lhs.assets == rhs.assets && lhs.readingSize == rhs.readingSize
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(machineID)
        hasher.combine(sessionID)
        hasher.combine(folder)
        hasher.combine(isLocal)
        hasher.combine(assets)
        hasher.combine(readingSize)
    }

    /// The senders of a context, which two contexts never tell apart.
    private struct Senders: Sendable {
        let answer: @MainActor @Sendable (Hubloo_V1_CardAnswer) async -> Void
        let decline: @MainActor @Sendable (String) async -> Void
        let perform: @MainActor @Sendable (String) async -> Void
        let file: @MainActor @Sendable (String) async -> URL?
        let quickLook: @MainActor @Sendable ([String], Int) async -> Void
        let confirm: @MainActor @Sendable (Confirmation) async -> Bool
    }
}

/// CardKey is a key the reader pressed while the conversation has the focus, as the element of the
/// card they clicked last receives it in its `perform<Element>`: a click on the card, on its body or
/// on a control of its element, gives it the keys, until the reader clicks elsewhere in the
/// conversation, the focus leaves the conversation, as the composer takes it, or the card's question
/// settles. A key the card ignores does nothing.
public enum CardKey {
    /// The command of a digit, 0 to 9: `card/key/1`.
    public static func digit(_ digit: Int) -> String { "card/key/\(digit)" }
    /// The command of Return: `card/key/return`.
    public static let `return` = "card/key/return"
}

/// CardAssets is what the chat fetched so far of the assets a card lists (`card.assets`), by their
/// ids: each is fetched once through the store, which keeps it on disk, as its row first comes,
/// and the row is laid out again as it arrives. A layout reads it on any thread: an image decodes
/// at the size it is drawn, once, kept by `RowImages` under its machine, its session and its id. A
/// hosted view reads the bytes; a viewer that needs a file asks the context for one
/// (`CardContext.file`).
public struct CardAssets: Hashable, Sendable {
    /// The ids of the assets fetched.
    public let ready: Set<String>
    /// The ids of the assets the chat could not fetch: the element draws them missing rather than
    /// to come.
    public let failed: Set<String>
    /// The ids of the assets fetched whose bytes decode to no image: a type `RowImage` refuses, more
    /// pixels than it takes, a truncated file, or bytes that are not the media type the asset
    /// declares. The element draws them as it draws an asset it could not fetch, never to come.
    public let undecodable: Set<String>
    private let machineID: String
    private let sessionID: String
    /// How many images of these assets the chat decoded after a layout on the main thread missed
    /// them: the row is laid out again as each lands.
    private let decodes: Int
    private let bytes: CardAssetBytes

    /// The assets of a card of the session sessionID on the machine machineID, those given ready,
    /// as the gallery, the screenshots and the tests hold them.
    public init(
        ready: [String: Data] = [:], failed: Set<String> = [], undecodable: Set<String> = [], machineID: String = "",
        sessionID: String = ""
    ) {
        let bytes = CardAssetBytes()
        for (assetID, data) in ready { bytes.keep(data, for: assetID) }
        self.init(
            ready: Set(ready.keys), failed: failed, undecodable: undecodable, machineID: machineID,
            sessionID: sessionID, bytes: bytes)
    }

    init(
        ready: Set<String>, failed: Set<String>, undecodable: Set<String> = [], machineID: String, sessionID: String,
        decodes: Int = 0, bytes: CardAssetBytes
    ) {
        self.ready = ready
        self.failed = failed
        self.undecodable = undecodable
        self.machineID = machineID
        self.sessionID = sessionID
        self.decodes = decodes
        self.bytes = bytes
    }

    /// The bytes of the asset assetID, nil until it is ready.
    public func data(_ assetID: String) -> Data? {
        guard ready.contains(assetID) else { return nil }
        return bytes.data(for: assetID)
    }

    /// The image of the asset assetID decoded at most maxPixelSize on its long edge, which a layout
    /// gives up to twice the box it draws it in; nil until it is ready, when it is no image, and, on
    /// the main thread, until it is decoded: the layout draws its placeholder, the image decodes off
    /// the main thread, and the chat lays the row out again. Ask for it at the size you draw it before
    /// it is ready too: the chat decodes it at that size as it arrives, before the row is laid out
    /// again, so it shows at once. Bytes that decode to no image are tried once: the row is laid out
    /// again with the asset in `undecodable`.
    public func image(_ assetID: String, maxPixelSize: Int) -> RowImage? {
        let pixels = max(maxPixelSize, 1)
        guard let data = data(assetID) else {
            bytes.want(assetID, pixels: pixels)
            return nil
        }
        if let image = bytes.decoded(assetID, pixels: pixels) { return image }
        guard !undecodable.contains(assetID), !bytes.isUndecodable(assetID) else { return nil }
        let key = Self.imageKey(machineID: machineID, sessionID: sessionID, assetID: assetID)
        guard !Thread.isMainThread else {
            bytes.decodeLater(assetID, key: key, data: data, pixels: pixels)
            return nil
        }
        return bytes.decodeNow(assetID, key: key, data: data, pixels: pixels)
    }

    /// The key `RowImages` keeps the images of an asset by: its machine, its session and its id.
    static func imageKey(machineID: String, sessionID: String, assetID: String) -> String {
        "card-asset/\(machineID)/\(sessionID)/\(assetID)"
    }

    public static func == (lhs: CardAssets, rhs: CardAssets) -> Bool {
        lhs.ready == rhs.ready && lhs.failed == rhs.failed && lhs.undecodable == rhs.undecodable
            && lhs.machineID == rhs.machineID && lhs.sessionID == rhs.sessionID && lhs.decodes == rhs.decodes
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(ready)
        hasher.combine(failed)
        hasher.combine(undecodable)
        hasher.combine(machineID)
        hasher.combine(sessionID)
        hasher.combine(decodes)
    }
}

/// CardAssetBytes holds the bytes of the assets a chat fetched, by their ids, for the layouts of
/// every thread and the views it hosts, as long as the chat is open, and what their images need to
/// decode off the main thread: the media types their cards declare, the sizes the layouts asked for
/// an asset before it was ready, the images decoded, held weakly, as `RowImages` keeps them, and the
/// assets whose bytes decode to no image, which are never tried again.
final class CardAssetBytes: Sendable {
    private struct Held {
        var data: [String: Data] = [:]
        var mediaTypes: [String: String] = [:]
        var wanted: [String: Set<Int>] = [:]
        var decoded: [String: WeakImage] = [:]
        var decoding: Set<String> = []
        var undecodable: Set<String> = []
        var onDecoded: (@MainActor @Sendable (_ assetID: String) -> Void)?
    }

    /// An image held without keeping it: a layout that finds it gone misses, rather than decoding
    /// on the main thread.
    private struct WeakImage {
        weak var image: RowImage?
    }

    private let held = Mutex(Held())

    func keep(_ data: Data, for assetID: String) {
        held.withLock { $0.data[assetID] = data }
    }

    func data(for assetID: String) -> Data? {
        held.withLock { $0.data[assetID] }
    }

    /// Notes the media type the card declares for assetID: its bytes decode only as an image of that
    /// type. Those of an asset nothing declared, as the gallery and the tests hold them, decode as
    /// any image a row decodes.
    func declare(_ mediaType: String, for assetID: String) {
        held.withLock { $0.mediaTypes[assetID] = mediaType }
    }

    /// Notes that a layout draws the image of assetID, not ready yet, at pixels.
    func want(_ assetID: String, pixels: Int) {
        held.withLock { _ = $0.wanted[assetID, default: []].insert(pixels) }
    }

    /// The image of assetID decoded at pixels, while `RowImages` keeps it.
    func decoded(_ assetID: String, pixels: Int) -> RowImage? {
        held.withLock { $0.decoded[Self.name(assetID, pixels)]?.image }
    }

    /// Whether the bytes of assetID decoded to no image.
    func isUndecodable(_ assetID: String) -> Bool {
        held.withLock { $0.undecodable.contains(assetID) }
    }

    /// Runs action on the main thread, by the id of its asset, as an image a layout there missed is
    /// decoded, or as the bytes of an asset turn out to decode to no image.
    func onDecoded(_ action: @escaping @MainActor @Sendable (_ assetID: String) -> Void) {
        held.withLock { $0.onDecoded = action }
    }

    /// Decodes the image of assetID at pixels on the spot, off the main thread, as the media type
    /// its card declares; bytes that decode to no image of that type mark it undecodable.
    func decode(_ assetID: String, key: String, data: Data, pixels: Int) -> RowImage? {
        let mediaType = held.withLock { $0.mediaTypes[assetID] }
        guard let image = RowImages.shared.image(for: key, data: data, maxPixelSize: pixels, mediaType: mediaType)
        else {
            held.withLock { _ = $0.undecodable.insert(assetID) }
            return nil
        }
        held.withLock { $0.decoded[Self.name(assetID, pixels)] = WeakImage(image: image) }
        return image
    }

    /// Decodes the image of assetID at pixels on the spot, for a layout off the main thread: when it
    /// decodes to no image, the chat lays the row out again, which then knows the asset undecodable.
    func decodeNow(_ assetID: String, key: String, data: Data, pixels: Int) -> RowImage? {
        if let image = decode(assetID, key: key, data: data, pixels: pixels) { return image }
        if let action = held.withLock({ $0.onDecoded }) { Task { await action(assetID) } }
        return nil
    }

    /// Decodes the image of assetID at pixels away from the main thread, which a layout there missed,
    /// once however many layouts ask, then tells the chat, whether it decoded or not.
    func decodeLater(_ assetID: String, key: String, data: Data, pixels: Int) {
        let name = Self.name(assetID, pixels)
        guard held.withLock({ $0.decoding.insert(name).inserted }) else { return }
        Task.detached(priority: .userInitiated) { [self] in
            _ = decode(assetID, key: key, data: data, pixels: pixels)
            let action = held.withLock { held in
                held.decoding.remove(name)
                return held.onDecoded
            }
            if let action { await action(assetID) }
        }
    }

    /// Decodes the image of assetID, which just arrived, at every size a layout asked for it, off the
    /// main thread: the rows laid out again then find it, or find it undecodable.
    func predecode(_ assetID: String, key: String, data: Data) async {
        let sizes = held.withLock { $0.wanted[assetID] ?? [] }
        guard !sizes.isEmpty else { return }
        await Task.detached(priority: .userInitiated) { [self] in
            for pixels in sizes { _ = decode(assetID, key: key, data: data, pixels: pixels) }
        }.value
    }

    private static func name(_ assetID: String, _ pixels: Int) -> String {
        "\(assetID)@\(pixels)"
    }
}
