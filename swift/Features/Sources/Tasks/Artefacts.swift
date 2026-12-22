import DesignSystem
import FeatureCore
import Kit
import SwiftUI
import UniformTypeIdentifiers

/// ArtefactFiles is what the page of a task does with files and links: the panels that add them,
/// the preview that shows them, and the word that one could not be added.
@MainActor @Observable
final class ArtefactFiles {
    /// isImporting says the panel that picks files is open.
    var isImporting = false
    /// isLinking says the sheet that takes an address is open.
    var isLinking = false
    /// failure is the name of the last file or link that could not be added.
    var failure: String?
    /// preview is what Quick Look shows, nil for nothing.
    var preview: ArtefactPreview?

    /// add adds files to the artefacts a task sees, one after the other.
    func add(_ urls: [URL], to taskID: String, in board: TaskBoard) async {
        for url in urls {
            // A file picked in a panel is only read between the two calls.
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            do {
                try await board.addFile(at: url, to: taskID)
            } catch {
                failure = url.lastPathComponent
            }
        }
    }

    /// link adds an address, completed when its scheme was left out.
    func link(_ typed: String, to taskID: String, in board: TaskBoard) async {
        let address = Self.address(typed)
        do {
            try await board.addLink(address, to: taskID)
        } catch {
            failure = address
        }
    }

    /// address is a web address from what was typed.
    nonisolated static func address(_ typed: String) -> String {
        typed.contains("://") ? typed : "https://\(typed)"
    }

    /// open shows an artefact: a link in the browser, a file in Quick Look among the other files.
    func open(_ artefact: Hubloo_V1_Artefact, among artefacts: [Hubloo_V1_Artefact], openURL: OpenURLAction) {
        if artefact.kind == .link {
            if let url = URL(string: artefact.url), SafeLink.allows(url) { openURL(url) }
            return
        }
        let files = artefacts.filter { !$0.path.isEmpty }
        preview = ArtefactPreview(
            files: files.map { .init(url: URL(filePath: $0.path), title: $0.name) },
            selected: files.firstIndex { $0.id == artefact.id } ?? 0)
    }
}

/// ArtefactsSection shows the latest artefacts a task sees, and adds files and links.
struct ArtefactsSection: View {
    let taskID: String
    let artefacts: [Hubloo_V1_Artefact]
    let files: ArtefactFiles
    @Environment(Navigation.self) private var navigation

    /// shownCount is how many artefacts the page of a task shows.
    private static let shownCount = 5

    var body: some View {
        PageSection(String(localized: "Artefacts", bundle: #bundle)) {
            if artefacts.count > Self.shownCount {
                SecondaryButton(String(localized: "See all", bundle: #bundle)) {
                    navigation.tasks.openArtefacts(of: taskID)
                }
            }
            AddArtefactButton(files: files)
        } content: {
            if artefacts.isEmpty {
                AddLine(title: String(localized: "Add an artefact…", bundle: #bundle)) { files.isImporting = true }
            } else {
                ArtefactGrid(artefacts: Array(artefacts.prefix(Self.shownCount)), among: artefacts, files: files)
            }
        }
    }
}

/// AddArtefactButton is the "+" of the artefacts: a file, or a link.
struct AddArtefactButton: View {
    let files: ArtefactFiles
    @State private var isPresented = false

    var body: some View {
        PlainIconButton(.plus, help: String(localized: "Add an artefact", bundle: #bundle)) { isPresented.toggle() }
            .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 0) {
                    MenuItem(String(localized: "File…", bundle: #bundle)) {
                        isPresented = false
                        files.isImporting = true
                    }
                    MenuItem(String(localized: "Link…", bundle: #bundle)) {
                        isPresented = false
                        files.isLinking = true
                    }
                }
                .padding(Spacing.xxs)
                .frame(minWidth: Size.menu, alignment: .leading)
            }
    }
}

/// ArtefactGrid lays out artefacts as tiles, a click opening one.
struct ArtefactGrid: View {
    let artefacts: [Hubloo_V1_Artefact]
    /// among are the artefacts Quick Look steps through.
    let among: [Hubloo_V1_Artefact]
    let files: ArtefactFiles
    @Environment(\.openURL) private var openURL

    var body: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: Size.fileTileMinimum), spacing: Spacing.m, alignment: .top)],
            alignment: .leading, spacing: Spacing.m
        ) {
            ForEach(artefacts, id: \.id) { artefact in
                ArtefactTile(artefact: artefact)
                    .onTapGesture { open(artefact) }
                    .accessibilityAction { open(artefact) }
            }
        }
    }

    private func open(_ artefact: Hubloo_V1_Artefact) {
        files.open(artefact, among: among, openURL: openURL)
    }
}

/// ArtefactTile is an artefact with the picture the Mac makes of its file.
struct ArtefactTile: View {
    let artefact: Hubloo_V1_Artefact
    @State private var picture: Image?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        FileTile(
            artefact.name, symbol: TaskPresentation.symbol(of: artefact.kind), picture: picture,
            version: Int(artefact.version)
        )
        .task(id: artefact.path) {
            picture = await ArtefactPicture.make(of: artefact.path, scale: displayScale)
        }
    }
}

/// ArtefactsPage shows every artefact a task sees, found by name and by kind.
struct ArtefactsPage: View {
    let task: Hubloo_V1_Task
    let space: Hubloo_V1_Space
    let tree: TaskTree
    @Environment(Store.self) private var store
    @State private var files = ArtefactFiles()
    @State private var query = ""
    @State private var kind = Hubloo_V1_ArtefactKind.unspecified

    var body: some View {
        let title = String(localized: "Artefacts", bundle: #bundle)
        let all = store.tasks.page(of: task.id)?.artefacts ?? []
        VStack(spacing: 0) {
            PageHeader {
                TaskPath(task: task, space: space, tree: tree, page: title)
                Spacer(minLength: 0)
                AddArtefactButton(files: files)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    HStack(spacing: Spacing.m) {
                        InputField(String(localized: "Search", bundle: #bundle), text: $query, style: .onCard)
                            .frame(width: Size.field)
                        SegmentedPicker(
                            String(localized: "Kind", bundle: #bundle), options: Self.kinds, selection: $kind
                        )
                        .surface(.group)
                        .clipShape(.rect(cornerRadius: Radius.small))
                    }
                    ArtefactGrid(
                        artefacts: Self.found(query, kind: kind, in: all), among: all, files: files)
                }
                .padding(.horizontal, Spacing.chatSide)
                .padding(.bottom, Spacing.xl)
            }
        }
        .modifier(ArtefactDrop(taskID: task.id, files: files))
    }

    private static var kinds: [MenuOption<Hubloo_V1_ArtefactKind>] {
        [
            MenuOption(.unspecified, title: String(localized: "All", bundle: #bundle)),
            MenuOption(.file, title: String(localized: "Files", bundle: #bundle)),
            MenuOption(.image, title: String(localized: "Images", bundle: #bundle)),
            MenuOption(.video, title: String(localized: "Videos", bundle: #bundle)),
            MenuOption(.link, title: String(localized: "Links", bundle: #bundle)),
        ]
    }

    /// found are the artefacts of a kind, any for unspecified, whose name holds query.
    nonisolated static func found(
        _ query: String, kind: Hubloo_V1_ArtefactKind, in artefacts: [Hubloo_V1_Artefact]
    ) -> [Hubloo_V1_Artefact] {
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return artefacts.filter { artefact in
            (kind == .unspecified || artefact.kind == kind)
                && (typed.isEmpty || artefact.name.localizedStandardContains(typed))
        }
    }
}

/// ArtefactDrop makes a page take the files dropped anywhere on it, and holds the panels, the sheets
/// and the preview of its artefacts.
struct ArtefactDrop: ViewModifier {
    let taskID: String
    @Bindable var files: ArtefactFiles
    @Environment(Store.self) private var store
    @State private var isHovered = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if isHovered {
                    DropZone(String(localized: "Add to the artefacts", bundle: #bundle))
                }
            }
            .background { ArtefactPreviewHost(preview: $files.preview) }
            .overlay {
                FileDropArea(isEnabled: true) {
                    isHovered = $0
                } take: { dropped in
                    add(dropped.fileURLs)
                }
            }
            .fileImporter(isPresented: $files.isImporting, allowedContentTypes: [.item], allowsMultipleSelection: true)
        {
            if case .success(let urls) = $0 { add(urls) }
        }
            .sheet(isPresented: $files.isLinking) {
                PromptSheet(
                    String(localized: "Add a link", bundle: #bundle),
                    // The shape of an address reads the same in every language.
                    // swiftlint:disable:next design_system_text
                    placeholder: "https://…",
                    action: String(localized: "Add", bundle: #bundle)
                ) { typed in Task { await files.link(typed, to: taskID, in: store.tasks) } }
            }
            .confirmation(
                files.failure.map { .alert(String(localized: "“\($0)” could not be added", bundle: #bundle)) },
                subject: $files.failure
            ) { _ in }
    }

    private func add(_ urls: [URL]) {
        Task { await files.add(urls, to: taskID, in: store.tasks) }
    }
}
