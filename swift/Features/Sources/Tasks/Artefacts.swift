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

    /// ask opens the panel that picks files, or the sheet that takes an address.
    func ask(for source: ArtefactSource) {
        switch source {
        case .file: isImporting = true
        case .link: isLinking = true
        }
    }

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

    /// shownCount is how many artefacts the page of a task shows: a row of them.
    private static let shownCount = ArtefactGrid.columnCount

    var body: some View {
        PageSection(String(localized: "Artefacts", bundle: #bundle)) {
            if artefacts.count > Self.shownCount {
                QuietButton(String(localized: "See all", bundle: #bundle)) {
                    navigation.tasks.openArtefacts(of: taskID)
                }
            }
            AddArtefactButton(files: files)
        } content: {
            if artefacts.isEmpty {
                AddArtefactLine(files: files)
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
                AddArtefactMenu(files: files, isPresented: $isPresented)
            }
    }
}

/// AddArtefactLine is the grey line of a task that sees no artefact, which offers what the "+" does.
struct AddArtefactLine: View {
    let files: ArtefactFiles
    @State private var isPresented = false

    var body: some View {
        let title = String(localized: "Add an artefact…", bundle: #bundle)
        AddLine(title: title) { isPresented.toggle() }
            .background(alignment: .leading) {
                // The menu points at the words rather than at the middle of their line.
                Text(title).textStyle(.text).hidden()
                    .popover(isPresented: $isPresented, arrowEdge: .bottom) {
                        AddArtefactMenu(files: files, isPresented: $isPresented)
                    }
            }
    }
}

/// ArtefactSource is what an artefact is added from: a file, or a link.
enum ArtefactSource: CaseIterable {
    case file
    case link

    /// title is its entry in the menu.
    var title: String {
        switch self {
        case .file: String(localized: "File…", bundle: #bundle)
        case .link: String(localized: "Link…", bundle: #bundle)
        }
    }
}

/// AddArtefactMenu offers what an artefact is added from.
struct AddArtefactMenu: View {
    let files: ArtefactFiles
    @Binding var isPresented: Bool

    var body: some View {
        MenuPanel {
            ForEach(ArtefactSource.allCases, id: \.self) { source in
                MenuItem(source.title) {
                    isPresented = false
                    files.ask(for: source)
                }
            }
        }
    }
}

/// ArtefactGrid lays out artefacts as tiles, a click opening one: five to a row, fewer where they
/// would get too narrow.
struct ArtefactGrid: View {
    /// columnCount is how many tiles a row holds at most.
    static let columnCount = 5

    let artefacts: [Hubloo_V1_Artefact]
    /// among are the artefacts Quick Look steps through.
    let among: [Hubloo_V1_Artefact]
    let files: ArtefactFiles
    @Environment(\.openURL) private var openURL
    @State private var width: CGFloat = 0

    var body: some View {
        let column = GridItem(.flexible(), spacing: Spacing.m, alignment: .top)
        LazyVGrid(
            columns: Array(repeating: column, count: Self.columns(in: width)), alignment: .leading, spacing: Spacing.m
        ) {
            ForEach(artefacts, id: \.id) { artefact in
                ArtefactTile(artefact: artefact)
                    .onTapGesture { open(artefact) }
                    .accessibilityAction { open(artefact) }
            }
        }
        .onGeometryChange(for: CGFloat.self) {
            $0.size.width
        } action: {
            width = $0
        }
    }

    /// columns is how many tiles a row width wide holds.
    static func columns(in width: CGFloat) -> Int {
        let fitting = Int((width + Spacing.m) / (Size.fileTileMinimum + Spacing.m))
        return min(max(fitting, 1), columnCount)
    }

    private func open(_ artefact: Hubloo_V1_Artefact) {
        files.open(artefact, among: among, openURL: openURL)
    }
}

/// ArtefactTile is an artefact with what its file looks like.
struct ArtefactTile: View {
    let artefact: Hubloo_V1_Artefact
    @State private var look: FileLook?
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        FileTile(
            artefact.name, symbol: TaskPresentation.symbol(of: artefact.kind), look: look,
            version: Int(artefact.version)
        )
        .task(id: artefact.path) { look = await ArtefactLook.make(of: artefact, scale: displayScale) }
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
        let found = Self.found(query, kind: kind, in: all)
        VStack(spacing: 0) {
            PageHeader { TaskPath(task: task, space: space, tree: tree, page: title) }
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    HStack(spacing: Spacing.s) {
                        Text(title).textStyle(.title).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 0)
                        AddArtefactButton(files: files)
                    }
                    HStack(spacing: Spacing.m) {
                        InputField(String(localized: "Search", bundle: #bundle), text: $query, style: .onCard)
                            .frame(width: Size.field)
                        TextSwitcher(Self.kinds, selection: $kind, fillsWidth: false)
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel(LocalizedStringResource("Kind", bundle: #bundle))
                    }
                    ArtefactGrid(artefacts: found, among: all, files: files)
                        .animation(Motion.standard, value: found.map(\.id))
                }
                .padding(.horizontal, Spacing.chatSide)
                .padding(.top, Spacing.xxs)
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
            MenuOption(.link, title: String(localized: "Links", bundle: #bundle)),
            MenuOption(.video, title: String(localized: "Videos", bundle: #bundle)),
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
