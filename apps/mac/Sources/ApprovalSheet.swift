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
            Text("Autoriser le service de Hubloo").textStyle(.heading)
            Text(
                """
                Hubloo fait tourner un service en arrière-plan sur ce Mac : il garde tes sessions \
                et pilote les agents, même fenêtre fermée. Active Hubloo dans Réglages Système, \
                Général, Ouverture et extensions.
                """
            )
            .textStyle(.text)
            .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: Spacing.s) {
                Spacer()
                Button("Plus tard") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Ouvrir les Réglages") {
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
