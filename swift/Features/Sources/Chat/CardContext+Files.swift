import AppKit
import DesignSystem
import Foundation

/// The files of the folder of a card on this Mac: a path an element names is resolved in the
/// folder, checked, and only then handed to the Mac, by these seams alone. An element never calls
/// NSWorkspace on a path of the folder.
extension CardContext {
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
        guard let file = existingFile(path) else { return false }
        opener.open(file)
        return true
    }

    /// Shows the file at path of the worksite (`worksiteFile(_:)`) selected in its folder in the
    /// Finder, which runs nothing, as a target that shows a file in the Finder asks. Returns false
    /// when there is no such file to show.
    ///
    ///     _ = context.revealFile("apps/mac/project.yml")
    @MainActor
    @discardableResult
    public func revealFile(_ path: String) -> Bool {
        guard let file = existingFile(path) else { return false }
        opener.reveal(file)
        return true
    }

    /// Opens a window of Terminal at the folder at path of the worksite, "." for the worksite
    /// itself: the one way a card starts a shell. It opens only a folder of the worksite on this
    /// Mac, itself a folder and no link to one, under no link that leads out of the worksite.
    /// Returns false when it opens nothing.
    ///
    ///     _ = await context.openTerminal("apps/runner")
    @MainActor
    @discardableResult
    public func openTerminal(_ path: String) async -> Bool {
        guard let folder = terminalFolder(path) else { return false }
        // Terminal reads the path again once handed it: a folder swapped for a link in between opens
        // where the link leads. No check made before handing it over can rule that out.
        return await opener.terminal(folder)
    }

    /// The folder at path of the worksite a terminal may open in: a folder by `lstat`, so a link to
    /// one is refused, whose path with its links resolved stays in the worksite with its own; nil
    /// otherwise.
    func terminalFolder(_ path: String) -> URL? {
        guard let folder = worksiteFile(path) else { return nil }
        // A last slash would have lstat follow a link.
        var bare = folder.path(percentEncoded: false)
        while bare.count > 1, bare.hasSuffix("/") { bare.removeLast() }
        var status = stat()
        guard lstat(bare, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else { return nil }
        let root = URL(filePath: self.folder, directoryHint: .isDirectory).resolvingSymlinksInPath()
        guard folder.resolvingSymlinksInPath().pathComponents.starts(with: root.pathComponents) else { return nil }
        return folder
    }

    /// The file at path of the worksite when there is one, through its links.
    private func existingFile(_ path: String) -> URL? {
        guard let file = worksiteFile(path), FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        else { return nil }
        return file
    }
}

/// CardOpener hands a file of the folder of a card to the Mac once its context checked it: opens
/// it through `SafeFile`, shows it selected in the Finder, or opens a window of Terminal in it. It
/// is the one place of the chat that calls NSWorkspace on a path of the folder; the tests give the
/// context one that records what it is handed.
struct CardOpener: Sendable {
    let open: @MainActor @Sendable (URL) -> Void
    let reveal: @MainActor @Sendable (URL) -> Void
    /// Whether Terminal took the folder.
    let terminal: @MainActor @Sendable (URL) async -> Bool

    /// The Mac.
    static let mac = CardOpener(
        open: { SafeFile.open($0) },
        reveal: { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
        terminal: { folder in
            let workspace = NSWorkspace.shared
            guard let terminal = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else {
                return false
            }
            return (try? await workspace.open([folder], withApplicationAt: terminal, configuration: .init())) != nil
        })
}
