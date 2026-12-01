import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// The inspector of a session: "Session" and its machine on the line of the traffic lights, then the
/// blocks of its modules in the order of the service: the context, the limits, the running agents,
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
        // The header stays on the line of the traffic lights and the blocks scroll under it, never
        // into the title bar, where a double click zooms the window.
        VStack(spacing: Spacing.s) {
            if store.session(sessionID) != nil {
                // On the line of the traffic lights, as the + of the sidebar.
                InspectorHeader(machineName: InspectorHeader.machineName(of: sessionID, in: store))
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

/// The header of the inspector, "Session" and the name of the machine, as high as the line of the
/// traffic lights: it sits on the line of the "+" of the sidebar.
struct InspectorHeader: View {
    let machineName: String?

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Session", bundle: #bundle).textStyle(.heading).accessibilityAddTraits(.isHeader)
            Spacer(minLength: Spacing.s)
            if let machineName {
                Text(machineName).textStyle(.subtitle).lineLimit(1)
            }
        }
        .padding(.horizontal, Spacing.xxs)
        .frame(height: Size.titleBar)
    }

    /// machineName is the name of the machine the session sessionID runs on, nil while the store does
    /// not know it.
    @MainActor
    static func machineName(of sessionID: String, in store: Store) -> String? {
        name(store.machine(of: sessionID).flatMap { store.machineInfo[$0]?.name })
    }

    /// name is the name of a machine worth showing: nil for none or a blank one.
    static func name(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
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
        VStack(spacing: Spacing.s) {
            InspectorHeader(machineName: "MacBook Pro")
            Spacer()
        }
        .padding(Spacing.m)
        .frame(width: Size.inspector, height: Size.readableChat)
        .background(theme.background)
    }
}
