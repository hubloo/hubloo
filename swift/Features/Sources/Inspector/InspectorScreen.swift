import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// The inspector of a session: "Session" in the header row of the window, then the blocks of its
/// modules in the order of the service: the context, the limits, the machine, the running agents,
/// the tasks, git, the CI and the commits. The service computes every block, and a block with
/// nothing to show never reaches the app.
public struct InspectorScreen<ModuleContent: View>: View {
    let sessionID: String
    let store: Store
    let modules: ([Hubloo_V1_ModuleState]) -> ModuleContent
    @Environment(\.theme) private var theme

    /// The inspector of the session sessionID; modules draws the views of the modules of the session,
    /// given all at once in their order, below the header.
    public init(
        sessionID: String, store: Store, @ViewBuilder modules: @escaping ([Hubloo_V1_ModuleState]) -> ModuleContent
    ) {
        self.sessionID = sessionID
        self.store = store
        self.modules = modules
    }

    public var body: some View {
        // swiftlint:disable:next redundant_discardable_let
        let _ = BodyCount.record(.inspector)
        // The header stays in the header row of the window and the blocks scroll under it, never
        // into the row, where a double click fills the screen. The first block stands as high as
        // the switcher of the sidebar.
        VStack(spacing: Spacing.m) {
            if store.session(sessionID) != nil {
                InspectorHeader()
                    .padding(.top, Size.titleBarInset)
                    .padding(.horizontal, Spacing.m)
                ScrollView {
                    VStack(spacing: Spacing.s) {
                        modules(store.modules(for: sessionID))
                    }
                    .padding([.bottom, .horizontal], Spacing.m)
                }
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .background(theme.background)
    }
}

extension InspectorScreen where ModuleContent == EmptyView {
    /// The inspector of the session sessionID, without the views of its modules.
    public init(sessionID: String, store: Store) {
        self.init(sessionID: sessionID, store: store) { _ in EmptyView() }
    }
}

/// The header of the inspector, "Session" a step under the name of the app across the window, on the
/// edge of the blocks under it. The window lays the button that hides the inspector over its other
/// end, which it leaves free.
struct InspectorHeader: View {
    var body: some View {
        HStack(spacing: Spacing.s) {
            // A label alone: a click on it is the window's, to drag it, and a double click fills the
            // screen.
            Text("Session", bundle: #bundle)
                .textStyle(.sectionTitle)
                .lineLimit(1)
                .truncationMode(.tail)
                .allowsHitTesting(false)
                .accessibilityAddTraits(.isHeader)
                .layoutMark(.inspectorTitle)
            Spacer(minLength: Size.profileBlock)
        }
        .frame(height: Size.profileBlock)
    }
}

#Preview("Light") {
    InspectorPreview().previewEnvironment(.light)
}

#Preview("Dark") {
    InspectorPreview().previewEnvironment(.dark)
}

private struct InspectorPreview: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: Spacing.m) {
            InspectorHeader()
            Spacer()
        }
        .padding(.top, Size.titleBarInset)
        .padding(.horizontal, Spacing.m)
        .frame(width: Size.inspector, height: Size.windowHeight)
        .background(theme.background)
    }
}
