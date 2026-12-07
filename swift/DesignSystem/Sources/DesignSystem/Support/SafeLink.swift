import Foundation
import SwiftUI
import UniformTypeIdentifiers

#if os(macOS)
    import AppKit
#endif

/// SafeLink is the rule every link the agent writes goes through before it is drawn as a link, in
/// the text of a message or on a card, and again before a row or a view a card hosts opens it: a web
/// page or an address to write to opens, never a file, a shell or another app, which the agent could
/// otherwise reach through a click of the reader. A web address that names a user before its host
/// (`https://github.com@evil.example`) reads as one site and opens another: it is refused too.
public enum SafeLink {
    /// Whether link may be drawn as a link and opened.
    public static func allows(_ link: URL) -> Bool {
        switch link.scheme?.lowercased() {
        case "http", "https": link.host?.isEmpty == false && link.user == nil && link.password == nil
        case "mailto": true
        default: false
        }
    }
}

extension OpenURLAction {
    /// safeLinks opens the links SafeLink allows, as the system would, and nothing else: every view a
    /// card hosts gets it (`.environment(\.openURL, .safeLinks)`), so a link of Markdown in a field
    /// or a note opens no file and no app.
    public static var safeLinks: OpenURLAction {
        OpenURLAction { SafeLink.allows($0) ? .systemAction : .discarded }
    }
}

#if os(macOS)
    /// SafeFile is the rule a file of the worksite goes through before a card opens it in its app: a
    /// document opens, never a program, a script, an installer or a file the system runs, which a
    /// click would run outside the permissions of the agent. Such a file is shown in the Finder
    /// instead, where the user decides.
    public enum SafeFile {
        /// Whether file may open in its default app: false for an app or any other bundle, a script,
        /// an installer, a file of a type the system runs or that opens another address, and a file
        /// with an execute bit, its links followed.
        public static func opens(_ file: URL) -> Bool {
            guard file.isFileURL else { return false }
            let resolved = file.resolvingSymlinksInPath()
            for url in [file, resolved] where runs(extension: url.pathExtension) { return false }
            guard let values = try? resolved.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .contentTypeKey])
            else { return false }
            if values.isPackage == true { return false }
            if let type = values.contentType, refused.contains(where: type.conforms(to:)) { return false }
            if values.isDirectory == true { return true }
            let attributes = try? FileManager.default.attributesOfItem(atPath: resolved.path(percentEncoded: false))
            let permissions = (attributes?[.posixPermissions] as? NSNumber)?.intValue ?? 0
            return permissions & 0o111 == 0
        }

        /// Opens file in its default app when it may, or shows it selected in the Finder otherwise.
        @MainActor
        public static func open(_ file: URL) {
            if opens(file) {
                NSWorkspace.shared.open(file)
            } else {
                NSWorkspace.shared.activateFileViewerSelecting([file])
            }
        }

        /// Whether a file named with this extension runs something, or opens another address, as it
        /// opens, whatever its content says.
        static func runs(extension name: String) -> Bool {
            running.contains(name.lowercased())
        }

        /// The extensions of the files that run something, or open another address, as they open.
        private static let running: Set<String> = [
            "app", "command", "sh", "bash", "zsh", "csh", "ksh", "tool", "terminal", "workflow", "action",
            "pkg", "mpkg", "prefpane", "jar", "webloc", "inetloc", "fileloc", "mobileconfig", "shortcut",
        ]

        /// The types of the files that run something as they open.
        private static let refused: [UTType] = [
            .application, .applicationBundle, .executable, .unixExecutable, .shellScript, .bundle,
        ]
    }
#endif
