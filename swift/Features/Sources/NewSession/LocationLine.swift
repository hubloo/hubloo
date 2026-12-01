import DesignSystem
import FeatureCore
import Kit
import SwiftUI

#if os(macOS)
    import AppKit
#endif

/// LocationLine is the "Machine ⌄ / Dossier ⌄" line above the welcome of a new session. Each part
/// opens its menu: the machines, or the folders with a field to search or paste a path, the projects,
/// the recent folders outside them, and a way to browse the disk.
struct LocationLine: View {
    @Bindable var model: NewSessionModel
    let machines: [MachineChoice]
    let projects: [FolderChoice]
    let recents: [FolderChoice]
    @State private var isMachineMenuShown = false
    @State private var isFolderMenuShown = false

    var body: some View {
        HStack(spacing: Spacing.xxs) {
            LocationButton(machineName, symbol: .laptop, help: String(localized: "Machine", bundle: #bundle)) {
                isMachineMenuShown.toggle()
            }
            .popover(isPresented: $isMachineMenuShown, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(machines) { machine in
                        MenuItem(
                            machine.name, symbol: .laptop, isChecked: machine.id == model.machineID
                        ) {
                            model.machineID = machine.id
                            isMachineMenuShown = false
                        }
                    }
                }
                .padding(Spacing.xxs)
                .frame(minWidth: Size.machineMenu)
            }
            LocationSeparator()
            LocationButton(folderName, symbol: .folder, help: String(localized: "Folder", bundle: #bundle)) {
                isFolderMenuShown.toggle()
            }
            .popover(isPresented: $isFolderMenuShown, arrowEdge: .bottom) {
                FolderMenu(selection: model.folder, projects: projects, recents: recents) { folder in
                    model.folder = folder
                    isFolderMenuShown = false
                }
            }
        }
    }

    private var machineName: String {
        machines.first { $0.id == model.machineID }?.name ?? String(localized: "Machine", bundle: #bundle)
    }

    private var folderName: String {
        model.folder.flatMap { ProjectIndex.name(ofFolder: $0) } ?? String(localized: "Folder", bundle: #bundle)
    }
}

/// FolderMenu is the menu of the folder of a new session: the projects, then the recent folders
/// outside any project.
private struct FolderMenu: View {
    let selection: String?
    let projects: [FolderChoice]
    let recents: [FolderChoice]
    let onPick: (String) -> Void
    @State private var query = ""
    @State private var isFieldFocused = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SearchField(
                String(localized: "Search or paste a path…", bundle: #bundle), isFocused: $isFieldFocused,
                onKey: submit
            ) { query = $0 }
            .padding(.bottom, Spacing.xxs)
            if let path = NewSessionChoices.typedPath(query) {
                MenuItem(path, symbol: .path) { onPick(path) }
            }
            section(String(localized: "Projects", bundle: #bundle), NewSessionChoices.filter(projects, query: query))
            section(String(localized: "Recent", bundle: #bundle), NewSessionChoices.filter(recents, query: query))
            #if os(macOS)
                MenuItem(String(localized: "Browse…", bundle: #bundle), symbol: .browse) { browse() }
                    .padding(.top, Spacing.xxs)
            #endif
        }
        .padding(Spacing.xxs)
        .frame(width: Size.folderMenu)
        .onAppear { isFieldFocused = true }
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
        let matches = NewSessionChoices.filter(projects + recents, query: query)
        if let path = NewSessionChoices.typedPath(query) {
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
