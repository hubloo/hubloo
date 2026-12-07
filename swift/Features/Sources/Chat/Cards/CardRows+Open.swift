import AppKit
import DesignSystem
import Foundation
import Kit
import SwiftUI

/// The card of `open` (`OpenCard`), mapped onto the design system: a button per target, which a
/// click opens on this Mac, a file in its app, a folder in the Finder, a terminal in a folder, a page
/// in the browser. Its paths are resolved in the folder the agent works in and never leave it. A
/// session of another machine shows its buttons disabled. It hosts no view and sends no answer.
extension CardRows {
    /// The open card laid out at width, in the state the reader left it in.
    static func open(
        _ entry: CardEntry, state: CardRowState, context: CardContext, width: CGFloat, locale: Locale
    ) -> RowLayout {
        let content = openContent(entry.card.open, context: context)
        guard !content.targets.isEmpty else { return fallback(entry, state: state, width: width, locale: locale) }
        return ConversationLayouts.card(
            header: header(entry, default: .openApp), state: displayState(entry, locale: locale), isOpen: state.isOpen,
            isSending: state.isSending, buttons: [], actions: actionButtons(entry), width: width, locale: locale
        ) { ConversationLayouts.openBody(content, width: $0, locale: locale) }
    }

    /// The targets of an open card as the design system draws them, each clicked through the
    /// command of its place in the card; a target this app cannot open is left out.
    static func openContent(_ open: Hubloo_V1_OpenCard, context: CardContext) -> OpenCardContent {
        let targets = open.targets.enumerated().compactMap { index, target in
            openTarget(target, command: openCommand(index), context: context)
        }
        return OpenCardContent(
            targets: targets, folderName: (context.folder as NSString).lastPathComponent, opensHere: context.isLocal)
    }

    /// A target as the design system draws it; nil for a kind this app does not know, as a newer
    /// service may send, a file without a path or a page without an address it opens. A file that
    /// a card never opens, a program or a script, is drawn as shown in the Finder, where its click
    /// shows it (`SafeFile`).
    static func openTarget(
        _ target: Hubloo_V1_OpenTarget, command: String, context: CardContext
    ) -> OpenCardContent.Target? {
        let label = target.label.isEmpty ? nil : target.label
        switch target.kind {
        case .file:
            guard !target.path.isEmpty else { return nil }
            let kind: OpenTargetKind = openShowsInFinder(target.path, context: context) ? .finder : .file
            return .init(kind: kind, label: label, location: target.path, command: command)
        case .finder:
            return .init(kind: .finder, label: label, location: target.path, command: command)
        case .terminal:
            return .init(kind: .terminal, label: label, location: target.path, command: command)
        case .url:
            guard openPage(target.url) != nil else { return nil }
            return .init(kind: .web, label: label, location: target.url, command: command)
        case .unspecified, .UNRECOGNIZED:
            return nil
        }
    }

    /// Whether a click on the file at path shows it in the Finder rather than opening it: a program,
    /// a script or an installer of this Mac, which `SafeFile` never opens.
    static func openShowsInFinder(_ path: String, context: CardContext) -> Bool {
        guard let file = context.worksiteFile(path),
            FileManager.default.fileExists(atPath: file.path(percentEncoded: false))
        else { return false }
        return !SafeFile.opens(file)
    }

    /// The commands of the targets start with it, followed by the place of the target in the card.
    static let openCommandPrefix = commandPrefix + "target/"

    /// The command a click on the target at index runs.
    static func openCommand(_ index: Int) -> String { openCommandPrefix + String(index) }

    /// The place in the card of the target a command opens; nil for another command.
    static func openTargetIndex(_ command: String) -> Int? {
        guard command.hasPrefix(openCommandPrefix) else { return nil }
        return Int(command.dropFirst(openCommandPrefix.count))
    }

    /// The view the open card hosts in its slot: none.
    @MainActor
    static func openView(_ entry: CardEntry, state: CardRowState, context: CardContext) -> AnyView? {
        nil
    }

    /// The answer the open card sends: none.
    static func openAnswer(
        for entry: CardEntry, state: CardRowState, context: CardContext
    ) -> Hubloo_V1_CardAnswer? {
        nil
    }

    /// Opens the target a click on a button of the open card names, on this Mac; the state of the
    /// card never changes.
    @MainActor
    static func performOpen(
        _ command: String, entry: CardEntry, state: inout CardRowState, context: CardContext
    ) async -> Bool {
        guard let index = openTargetIndex(command), entry.card.open.targets.indices.contains(index) else {
            return false
        }
        await run(openPlan(entry.card.open.targets[index], context: context), context: context)
        return false
    }

    // MARK: - What a click opens

    /// OpenPlan is what a click on a target of an open card does on this Mac.
    enum OpenPlan: Equatable {
        /// Opens the file or folder at a path of the worksite through `CardContext.openFile`: a
        /// document in its app, a folder in the Finder, a program shown in the Finder.
        case file(String)
        /// Opens a window of Terminal in a folder of the worksite.
        case terminal(URL)
        /// Opens a page this Mac serves in the browser.
        case page(URL)
        /// Opens a page another machine serves in the browser, once the user confirmed it.
        case confirmPage(URL)
        /// Opens nothing: the session runs on another machine, or the target is gone or leaves the
        /// worksite.
        case nothing
    }

    /// What a click on target does, the worksite being the folder of context. A folder shows in the
    /// Finder, and a file shown in the Finder shows its folder; a terminal opens in a folder, or in
    /// the folder of a file; a page is asked for unless this Mac serves it.
    static func openPlan(_ target: Hubloo_V1_OpenTarget, context: CardContext) -> OpenPlan {
        guard context.isLocal else { return .nothing }
        switch target.kind {
        case .url:
            guard let page = openPage(target.url) else { return .nothing }
            return openIsServedHere(page) ? .page(page) : .confirmPage(page)
        case .file:
            guard openIsFolder(target.path, context: context) != nil else { return .nothing }
            return .file(target.path)
        case .finder:
            let path = target.path.isEmpty ? "." : target.path
            guard let isFolder = openIsFolder(path, context: context) else { return .nothing }
            return .file(isFolder ? path : openParent(path))
        case .terminal:
            let path = target.path.isEmpty ? "." : target.path
            guard let isFolder = openIsFolder(path, context: context),
                let folder = context.worksiteFile(isFolder ? path : openParent(path))
            else { return .nothing }
            return .terminal(folder)
        case .unspecified, .UNRECOGNIZED:
            return .nothing
        }
    }

    /// Whether the file at path of the worksite is a folder, through its links; nil when there is
    /// none, or when the path leaves the worksite.
    static func openIsFolder(_ path: String, context: CardContext) -> Bool? {
        guard !path.isEmpty, let url = context.worksiteFile(path) else { return nil }
        return openIsFolder(url)
    }

    /// Whether the file at url is a folder, through its links; nil when there is none.
    static func openIsFolder(_ url: URL) -> Bool? {
        guard let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]) else {
            return nil
        }
        return values.isDirectory == true
    }

    /// The folder of the file at path, "." for the worksite itself.
    static func openParent(_ path: String) -> String {
        let parent = (path as NSString).deletingLastPathComponent
        return parent.isEmpty ? "." : parent
    }

    /// The address of a page a card opens, one `SafeLink` allows; nil otherwise.
    static func openPage(_ address: String) -> URL? {
        guard let url = URL(string: address), SafeLink.allows(url) else { return nil }
        return url
    }

    /// Whether this Mac serves the page: its host is the loopback, as a server of the worksite runs.
    static func openIsServedHere(_ page: URL) -> Bool {
        guard let host = page.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")) else {
            return false
        }
        if ["localhost", "::1", "0.0.0.0"].contains(host) || host.hasSuffix(".localhost") { return true }
        let octets = host.split(separator: ".", omittingEmptySubsequences: false)
        return octets.count == 4 && octets.first == "127" && octets.allSatisfy { UInt8($0) != nil }
    }

    /// Does what plan says on this Mac.
    @MainActor
    private static func run(_ plan: OpenPlan, context: CardContext) async {
        switch plan {
        case .file(let path):
            context.openFile(path)
        case .terminal(let folder):
            await openTerminal(in: folder)
        case .page(let page):
            NSWorkspace.shared.open(page)
        case .confirmPage(let page):
            guard await context.confirm(ConversationLayouts.openConfirmation(page, locale: .current)) else { return }
            NSWorkspace.shared.open(page)
        case .nothing:
            break
        }
    }

    /// Opens a window of Terminal in folder, a folder of the worksite: the one path of a card the app
    /// hands an app other than the Finder, which `CardContext.openFile` does not cover. It opens
    /// nothing unless folder is still a folder.
    @MainActor
    private static func openTerminal(in folder: URL) async {
        let workspace = NSWorkspace.shared
        guard openIsFolder(folder) == true,
            let terminal = workspace.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        else { return }
        _ = try? await workspace.open([folder], withApplicationAt: terminal, configuration: .init())
    }
}
