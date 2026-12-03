import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// DirectoryBrowser shows the disk of a machine the file panel of the Mac does not reach, in the menu
/// of the folder of a new session: the directory shown and the way up, the directories inside it,
/// each of which a click opens, and the button that chooses it.
struct DirectoryBrowser: View {
    let model: DirectoryBrowserModel
    let onChoose: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            if let failure = model.failure {
                FailureLine(failure.text, retry: failure.canRetry ? { Task { await model.retry() } } : nil)
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, Spacing.xxs)
            }
            if !model.directories.isEmpty {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(model.directories, id: \.path) { directory in
                            MenuItem(directory.name, symbol: .folder) { Task { await model.open(directory) } }
                        }
                    }
                }
                .frame(maxHeight: Size.directoryList)
                .fixedSize(horizontal: false, vertical: true)
            }
            if let path = model.path, let name = model.name {
                HStack {
                    Spacer(minLength: 0)
                    ActionButton(String(localized: "Choose “\(name)”", bundle: #bundle)) { onChoose(path) }
                }
                .padding(.top, Spacing.xs)
                .padding(.horizontal, Spacing.xxs)
            }
        }
        .task { await model.start() }
        .onDisappear { model.cancel() }
    }

    /// header is the directory shown, the button that goes up to the one that holds it, and the
    /// spinner of a listing on its way.
    private var header: some View {
        HStack(spacing: Spacing.xs) {
            PlainIconButton(.chevronLeft, help: String(localized: "Enclosing Folder", bundle: #bundle), size: .small) {
                Task { await model.up() }
            }
            .disabled(model.parent == nil)
            if let path = model.path {
                Text(verbatim: PathDisplay.abbreviated(path, home: model.home ?? ""))
                    .textStyle(.mono, tone: .secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(path)
            }
            Spacer(minLength: 0)
            if model.isLoading {
                Spinner(size: .small)
            }
        }
        .padding(.horizontal, Spacing.xxs)
        .padding(.bottom, Spacing.xxs)
    }
}
