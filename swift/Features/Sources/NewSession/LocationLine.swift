import DesignSystem
import FeatureCore
import Kit
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// LocationLine is the "Machine ⌄ / Dossier ⌄" line above the welcome of a new session. Each part
/// opens its menu: the machines, those not connected faded behind their state, or the folders with a
/// field to search or paste a path, the folders of the user, the recent folders outside them, and a
/// way to browse the disk: the file panel of the Mac for this Mac, the directories its service lists
/// for another machine. When a provider of the machine would prepare a worksite for the folder, a
/// third part names the branch the agent will work on, and its menu chooses between the worksites
/// offered and the folder itself.
struct LocationLine: View {
    @Bindable var model: NewSessionModel
    let machines: [MachineChoice]
    let folders: [FolderChoice]
    let recents: [FolderChoice]
    /// browsing is how the menu of the folder browses the disk of the machine chosen.
    let browsing: FolderBrowsing
    /// home is the home of the machine chosen, which "~" stands for in a typed path: the one of this
    /// Mac, or the one the service of another machine named; nil until it did.
    let home: String?
    @State private var isMachineMenuShown = false
    @State private var isFolderMenuShown = false
    @State private var isWorksiteMenuShown = false

    var body: some View {
        HStack(spacing: Spacing.xxs) {
            LocationButton(
                machineName, symbol: machine?.symbol ?? .laptop, help: String(localized: "Machine", bundle: #bundle),
                badge: machine.flatMap { Self.badge(of: $0) }
            ) {
                isMachineMenuShown.toggle()
            }
            .popover(isPresented: $isMachineMenuShown, arrowEdge: .bottom) {
                MachineMenu(machines: machines, selection: model.machineID) { machineID in
                    model.pick(machine: machineID)
                    isMachineMenuShown = false
                }
            }
            LocationSeparator()
            LocationButton(folderName, symbol: .folder, help: String(localized: "Folder", bundle: #bundle)) {
                isFolderMenuShown.toggle()
            }
            .popover(isPresented: $isFolderMenuShown, arrowEdge: .bottom) {
                FolderMenu(
                    selection: model.folder, folders: folders, recents: recents, browsing: browsing,
                    home: home
                ) { folder in
                    model.folder = folder
                    isFolderMenuShown = false
                }
            }
            if let worksites = model.worksites {
                LocationSeparator()
                LocationButton(
                    worksites.title(of: model.worksite), symbol: .branch,
                    help: String(localized: "Where the agent works", bundle: #bundle),
                    isAccented: model.worksite != ""
                ) {
                    isWorksiteMenuShown.toggle()
                }
                .popover(isPresented: $isWorksiteMenuShown, arrowEdge: .bottom) {
                    WorksiteMenu(entries: worksites.entries, selection: model.worksite) { choice in
                        model.worksite = choice
                        isWorksiteMenuShown = false
                    }
                }
            }
        }
    }

    /// badge is the state of a machine the app does not follow live, which says why its stream last
    /// failed to open when the app knows; nil for a machine connected.
    nonisolated static func badge(of machine: MachineChoice) -> StateBadge? {
        guard !machine.isConnected else { return nil }
        // The symbols of the states the settings of the machines show.
        return switch machine.failure {
        case .keyRefused:
            StateBadge(
                .keyRefused, label: String(localized: "This machine refuses your key: pair it again", bundle: #bundle))
        case .untrusted:
            StateBadge(
                .untrusted,
                label: String(localized: "This machine doesn’t prove the key it was paired with", bundle: #bundle))
        case .unreachable, nil:
            StateBadge(.offline, label: String(localized: "Offline", bundle: #bundle))
        }
    }

    private var machine: MachineChoice? {
        machines.first { $0.id == model.machineID }
    }

    private var machineName: String {
        machine?.name ?? String(localized: "Machine", bundle: #bundle)
    }

    private var folderName: String {
        guard let folder = model.folder else { return String(localized: "Folder", bundle: #bundle) }
        return folders.first { $0.id == FolderIndex.key(ofFolder: folder) }?.name
            ?? FolderIndex.name(ofFolder: folder) ?? folder
    }
}

/// MachineMenu is the menu of the machine of a new session: every machine, the one chosen checked,
/// those the app does not follow live faded behind their state, which a session cannot start on.
struct MachineMenu: View {
    let machines: [MachineChoice]
    let selection: String?
    let onPick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(machines) { machine in
                MenuItem(
                    machine.name, symbol: machine.symbol, isChecked: machine.id == selection,
                    badge: LocationLine.badge(of: machine)
                ) { onPick(machine.id) }
                .disabled(!machine.isConnected)
            }
        }
        .padding(Spacing.xxs)
        .frame(minWidth: Size.machineMenu)
    }
}

/// WorksiteMenu is the menu of the worksite of a new session: each worksite the providers of the
/// machine offer, then the folder, a checkmark on the choice.
struct WorksiteMenu: View {
    let entries: [FolderWorksites.Entry]
    let selection: String?
    let onPick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(entries) { entry in
                MenuItem(entry.title, symbol: .branch, detail: entry.detail, isChecked: entry.id == selection) {
                    onPick(entry.id)
                }
            }
        }
        .padding(Spacing.xxs)
        .frame(minWidth: Size.machineMenu, alignment: .leading)
    }
}

/// FolderBrowsing is how the menu of the folder browses the disk of a machine: the file panel of the
/// Mac for this Mac, the directories its service lists for another machine.
enum FolderBrowsing {
    case panel
    case service(DirectoryBrowserModel)

    /// of is how the disk of the machine machineID among machines is browsed: the file panel of the
    /// Mac for this Mac, the directories its service lists, through store, for another, its browser
    /// kept by keeper.
    @MainActor
    static func of(_ machineID: String?, among machines: [MachineChoice], in store: Store, keeper: BrowserKeeper)
        -> FolderBrowsing
    {
        guard let machineID, machines.first(where: { $0.id == machineID })?.isLocal == false else { return .panel }
        return .service(keeper.model(for: machineID) { path in try await store.directories(on: machineID, in: path) })
    }

    /// home is what "~" stands for on the machine browsed: the home of this Mac, or the one the
    /// service of another machine named, nil until it did.
    @MainActor var home: String? {
        guard case .service(let browser) = self else { return NSHomeDirectory() }
        return browser.home
    }
}

/// FolderMenu is the menu of the folder of a new session: the folders of the user, then the recent
/// folders outside them, then the way to browse the disk, which for a machine other than this Mac
/// shows its directories in place of the menu.
struct FolderMenu: View {
    let selection: String?
    let folders: [FolderChoice]
    let recents: [FolderChoice]
    let browsing: FolderBrowsing
    /// home is what "~" stands for in a typed path, nil while unknown.
    let home: String?
    let onPick: (String) -> Void
    @State private var query = ""
    @State private var isFieldFocused = false
    @State private var isBrowsing = false

    var body: some View {
        Group {
            if isBrowsing, case .service(let browser) = browsing {
                DirectoryBrowser(model: browser, onChoose: onPick)
            } else {
                menu
            }
        }
        .padding(Spacing.xxs)
        .frame(width: Size.folderMenu)
        .task {
            // The home of another machine, which "~" stands for, is known once its service named it.
            if case .service(let browser) = browsing { await browser.start() }
        }
    }

    private var menu: some View {
        VStack(alignment: .leading, spacing: 0) {
            SearchField(
                String(localized: "Search or paste a path…", bundle: #bundle), isFocused: $isFieldFocused,
                onKey: submit
            ) { query = $0 }
            .padding(.bottom, Spacing.xxs)
            if let path = NewSessionChoices.typedPath(query, home: home) {
                MenuItem(path, symbol: .path) { onPick(path) }
            }
            section(String(localized: "Folders", bundle: #bundle), NewSessionChoices.filter(folders, query: query))
            section(String(localized: "Recent", bundle: #bundle), NewSessionChoices.filter(recents, query: query))
            browseItem
                .padding(.top, Spacing.xxs)
        }
        .onAppear { isFieldFocused = true }
    }

    @ViewBuilder private var browseItem: some View {
        switch browsing {
        case .panel:
            #if os(macOS)
                MenuItem(String(localized: "Browse…", bundle: #bundle), symbol: .browse) { browse() }
            #endif
        case .service:
            MenuItem(String(localized: "Browse…", bundle: #bundle), symbol: .browse) { isBrowsing = true }
        }
    }

    @ViewBuilder private func section(_ title: String, _ folders: [FolderChoice]) -> some View {
        if !folders.isEmpty {
            SectionLabel(title)
            ForEach(folders) { folder in
                MenuItem(
                    folder.name, symbol: .folder, detail: folder.detail,
                    isChecked: folder.id == selection
                ) { onPick(folder.id) }
            }
        }
    }

    /// submit picks the typed path or the first folder on Return.
    private func submit(_ key: SearchFieldKey) -> Bool {
        guard key == .submit else { return false }
        pickTypedPathOrFirst()
        return true
    }

    private func pickTypedPathOrFirst() {
        let matches = NewSessionChoices.filter(folders + recents, query: query)
        if let path = NewSessionChoices.typedPath(query, home: home) {
            onPick(path)
        } else if let first = matches.first {
            onPick(first.id)
        }
    }

    #if os(macOS)
        private func browse() {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = String(localized: "Choose", bundle: #bundle)
            if panel.runModal() == .OK, let url = panel.url {
                onPick(url.path(percentEncoded: false))
            }
        }
    #endif
}

/// BrowsingKey is what the home of the machine chosen is read again for: another machine, or one that
/// connects.
struct BrowsingKey: Hashable {
    let machineID: String?
    let isConnected: Bool
}

/// WorksitesKey is what the worksites of a new session depend on: asked again whenever the machine,
/// its connection or the folder changes.
struct WorksitesKey: Hashable {
    let machineID: String?
    let folder: String?
    let isConnected: Bool
}

/// BrowserKeeper keeps the browser of the disk of the machine chosen, made the first time it is
/// needed, so the menu of the folder opens again where it was left while the machine stays chosen.
/// It is no observable state: making the browser draws nothing, the browser itself does.
@MainActor
final class BrowserKeeper {
    private var machineID: String?
    private var browser: DirectoryBrowserModel?

    /// model is the browser of machineID, which list feeds.
    func model(for machineID: String, list: @escaping DirectoryBrowserModel.Lister) -> DirectoryBrowserModel {
        if let browser, self.machineID == machineID { return browser }
        let made = DirectoryBrowserModel(list: list)
        self.machineID = machineID
        browser = made
        return made
    }
}
