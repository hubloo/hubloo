import AppKit
import QuickLookUI

/// PreviewItems are the files Quick Look shows from the conversation, the assets of a card written
/// in clear, and the one it shows first. They never change, so the panel reads them from any thread.
final class PreviewItems: NSObject, QLPreviewPanelDataSource, @unchecked Sendable {
    let files: [URL]
    let selected: Int

    init(_ files: [URL], selected: Int) {
        self.files = files
        self.selected = min(max(selected, 0), max(files.count - 1, 0))
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel?) -> Int {
        files.count
    }

    nonisolated func previewPanel(_ panel: QLPreviewPanel?, previewItemAt index: Int) -> (any QLPreviewItem)? {
        files.indices.contains(index) ? files[index] as NSURL : nil
    }
}

/// The conversation holds the Quick Look panel of the assets of its cards: it takes the focus as it
/// shows them, which puts it in the responder chain the panel asks for its controller.
extension TranscriptDocument {
    /// Shows files in Quick Look, the one at selected first: in the panel already open on files of
    /// the conversation, or in the panel it opens.
    func preview(_ files: [URL], selected: Int) {
        let items = PreviewItems(files, selected: selected)
        previewItems = items
        window?.makeFirstResponder(self)
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, panel.dataSource is PreviewItems {
            panel.dataSource = items
            panel.reloadData()
            panel.currentPreviewItemIndex = items.selected
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// Closes the panel while it shows files of the conversation, as the chat closes and erases them.
    func endPreview() {
        guard previewItems != nil else { return }
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible {
            panel.orderOut(nil)
        }
        previewItems = nil
    }

    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel?) -> Bool {
        MainActor.assumeIsolated { previewItems != nil }
    }

    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated {
            panel?.dataSource = previewItems
            panel?.currentPreviewItemIndex = previewItems?.selected ?? 0
        }
    }

    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated {
            panel?.dataSource = nil
        }
    }
}
