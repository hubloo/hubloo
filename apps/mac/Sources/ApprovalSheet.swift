import DesignSystem
import ServiceSetup
import SwiftUI

/// Explains why the service needs the approval of the user, and opens System Settings where it is
/// given.
struct ApprovalSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Allow the Hubloo service").textStyle(.heading)
            Text(
                """
                Hubloo runs a background service on this Mac: it keeps your sessions and drives \
                the agents, even with the window closed. Turn Hubloo on in System Settings, \
                General, Login Items & Extensions.
                """
            )
            .textStyle(.text)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s) {
                Spacer()
                Button("Later") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Open Settings") {
                    SMAppServiceInstaller.openSystemSettings()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .tint(theme.accent)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 420)
        .background(theme.surface)
    }
}
