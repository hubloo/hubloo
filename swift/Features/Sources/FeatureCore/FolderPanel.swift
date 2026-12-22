import Foundation

#if os(macOS)
    import AppKit
#endif

/// FolderPanel is the file panel of the Mac, which picks a folder of its disk.
@MainActor
public enum FolderPanel {
    /// choose shows the panel, and returns the path of the folder the user chose, nil for none.
    public static func choose() -> String? {
        #if os(macOS)
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = String(localized: "Choose", bundle: #bundle)
            return panel.runModal() == .OK ? panel.url?.path(percentEncoded: false) : nil
        #else
            return nil
        #endif
    }
}
