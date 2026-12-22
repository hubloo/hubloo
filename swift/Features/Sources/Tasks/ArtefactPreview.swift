import AppKit
import QuickLookUI
import SwiftUI

/// ArtefactPreview is what Quick Look shows of the artefacts: files under the names they were added
/// with, and the one it shows first. It never changes, so the panel reads it from any thread.
final class ArtefactPreview: NSObject, QLPreviewPanelDataSource, @unchecked Sendable {
    /// File is a file and the name it shows.
    final class File: NSObject, QLPreviewItem, @unchecked Sendable {
        let url: URL
        let title: String

        init(url: URL, title: String) {
            self.url = url
            self.title = title
        }

        var previewItemURL: URL? { url }
        var previewItemTitle: String? { title }
    }

    let files: [File]
    let selected: Int

    init(files: [File], selected: Int) {
        self.files = files
        self.selected = selected
    }

    nonisolated func numberOfPreviewItems(in panel: QLPreviewPanel?) -> Int { files.count }

    nonisolated func previewPanel(_ panel: QLPreviewPanel?, previewItemAt index: Int) -> (any QLPreviewItem)? {
        files.indices.contains(index) ? files[index] : nil
    }
}

/// ArtefactPreviewHost holds the Quick Look panel of the artefacts of a page: it takes the focus as
/// it shows them, which puts it in the responder chain the panel asks for its controller.
struct ArtefactPreviewHost: NSViewRepresentable {
    @Binding var preview: ArtefactPreview?

    func makeNSView(context: Context) -> ArtefactPreviewView { ArtefactPreviewView() }

    func updateNSView(_ view: ArtefactPreviewView, context: Context) {
        guard let preview, view.preview !== preview else { return }
        view.show(preview)
        // Told once: the same artefact clicked again opens again.
        Task { @MainActor in self.preview = nil }
    }

    static func dismantleNSView(_ view: ArtefactPreviewView, coordinator: ()) {
        view.close()
    }
}

/// ArtefactPreviewView is the view of an ArtefactPreviewHost.
final class ArtefactPreviewView: NSView {
    private(set) var preview: ArtefactPreview?

    override var acceptsFirstResponder: Bool { true }

    /// show opens the panel on preview, or turns the one open to it.
    func show(_ preview: ArtefactPreview) {
        self.preview = preview
        window?.makeFirstResponder(self)
        guard let panel = QLPreviewPanel.shared() else { return }
        if panel.isVisible, panel.dataSource is ArtefactPreview {
            panel.dataSource = preview
            panel.reloadData()
            panel.currentPreviewItemIndex = preview.selected
        } else {
            panel.makeKeyAndOrderFront(nil)
        }
    }

    /// close closes the panel while it shows the artefacts of the page, as the page goes.
    func close() {
        guard preview != nil else { return }
        preview = nil
        if QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(), panel.isVisible,
            panel.dataSource is ArtefactPreview
        {
            panel.orderOut(nil)
        }
    }

    override nonisolated func acceptsPreviewPanelControl(_ panel: QLPreviewPanel?) -> Bool {
        MainActor.assumeIsolated { preview != nil }
    }

    override nonisolated func beginPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated {
            panel?.dataSource = preview
            panel?.currentPreviewItemIndex = preview?.selected ?? 0
        }
    }

    override nonisolated func endPreviewPanelControl(_ panel: QLPreviewPanel?) {
        MainActor.assumeIsolated { panel?.dataSource = nil }
    }
}
