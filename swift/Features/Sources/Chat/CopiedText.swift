import AppKit
import Synchronization

/// CopiedText is the text a copy of the conversation takes, read away from the main thread: a
/// selection across thousands of rows lays out those far from the view again. The pasteboard holds
/// the promise of it at once; a paste that comes before the text is read waits for it, the main
/// thread of this app included when the paste is its own: about half a second for a whole
/// session of 20,000 items, right after the copy.
final class CopiedText: NSObject, NSPasteboardItemDataProvider, Sendable {
    private let text = Mutex<String?>(nil)
    private let ready = DispatchSemaphore(value: 0)

    /// Keeps the text read, and wakes whoever waits for it.
    func finish(_ read: String) {
        text.withLock { $0 = read }
        ready.signal()
    }

    /// The text, once read: it waits for it when it is still being read.
    func wait() -> String {
        if let read = text.withLock({ $0 }) { return read }
        ready.wait()
        ready.signal()
        return text.withLock { $0 } ?? ""
    }

    /// Writes the promise of the text to a pasteboard, in place of what it held.
    @MainActor
    func write(to pasteboard: NSPasteboard) {
        let item = NSPasteboardItem()
        item.setDataProvider(self, forTypes: [.string])
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    func pasteboard(
        _ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType
    ) {
        item.setString(wait(), forType: type)
    }
}
