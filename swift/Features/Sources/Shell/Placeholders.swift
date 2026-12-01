import DesignSystem
import FeatureCore
import Kit
import Sidebar
import SwiftUI

/// ChatPlaceholder fills the chat slot until the chat is built: the title of the session, as the
/// header of the chat shows it.
public struct ChatPlaceholder: View {
    let sessionID: String
    @Environment(Store.self) private var store

    /// ChatPlaceholder stands for the chat of sessionID.
    public init(sessionID: String) {
        self.sessionID = sessionID
    }

    public var body: some View {
        VStack(alignment: .leading) {
            if let session = store.session(sessionID) {
                Text(SessionPresentation.title(of: session))
                    .textStyle(.title)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// InspectorPlaceholder fills the inspector slot until the inspector is built: its header, "Session"
/// and the name of the machine, on the line of the traffic lights.
public struct InspectorPlaceholder: View {
    let sessionID: String
    @Environment(Store.self) private var store

    /// InspectorPlaceholder stands for the inspector of sessionID.
    public init(sessionID: String) {
        self.sessionID = sessionID
    }

    public var body: some View {
        HStack(spacing: Spacing.xs) {
            Text("Session", bundle: #bundle).textStyle(.heading)
            if let name = machineName {
                Text(name).textStyle(.subtitle)
            }
            Spacer()
        }
        .frame(height: Size.titleBar)
        .padding(.top, Size.titleBarInset)
        .padding(.horizontal, Spacing.xs)
        .padding(.trailing, ShellLayout.gutter)
    }

    private var machineName: String? {
        store.machine(of: sessionID).flatMap { store.machineInfo[$0]?.name }.flatMap { $0.isEmpty ? nil : $0 }
    }
}
