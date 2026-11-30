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
            LocationButton(machineName, symbol: .laptop, help: "Machine") {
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
            LocationButton(folderName, symbol: .folder, help: "Dossier") {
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
        machines.first { $0.id == model.machineID }?.name ?? "Machine"
    }

    private var folderName: String {
        model.folder.flatMap { ProjectIndex.name(ofFolder: $0) } ?? "Dossier"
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
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SearchField("Chercher ou coller un chemin…", text: $query, isFocused: $isFieldFocused)
                .padding(.bottom, Spacing.xxs)
                .onSubmit { pickTypedPathOrFirst() }
            if let path = NewSessionChoices.typedPath(query) {
                MenuItem(path, symbol: .path) { onPick(path) }
            }
            section("Projets", NewSessionChoices.filter(projects, query: query))
            section("Récents", NewSessionChoices.filter(recents, query: query))
            #if os(macOS)
                MenuItem("Parcourir…", symbol: .browse) { browse() }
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
            panel.prompt = "Choisir"
            if panel.runModal() == .OK, let url = panel.url {
                onPick(url.path(percentEncoded: false))
            }
        }
    #endif
}
