import DesignSystem
import FeatureCore
import Kit
import SwiftUI

/// ImportOfferView offers, once, when a machine is added, to import the conversations it already
/// holds and the new ones held outside the app. "Continue" sends the choice to the service of the
/// machine, which keeps it; "Later" goes on without it. The settings change it afterwards.
public struct ImportOfferView: View {
    let machine: OfferedMachine
    let socketPath: String
    @State private var model = ImportOfferModel()
    @Environment(Store.self) private var store
    @Environment(SettingsModel.self) private var settings
    @Environment(\.theme) private var theme

    /// ImportOfferView offers the options of machine, added through socketPath when the settings
    /// lack it.
    public init(machine: OfferedMachine, socketPath: String) {
        self.machine = machine
        self.socketPath = socketPath
    }

    public var body: some View {
        VStack(spacing: 0) {
            Image(.history)
                .iconSize(.large)
                .foregroundStyle(theme.textSecondary)
                .padding(.bottom, Spacing.m)
            Text(machine.name)
                .textStyle(.title)
                .padding(.bottom, Spacing.xxs)
            Text("Find your terminal conversations in search.", bundle: #bundle)
                .textStyle(.text, tone: .secondary)
                .multilineTextAlignment(.center)
                .padding(.bottom, Spacing.xl)
            SettingsGroup {
                SettingsRow(String(localized: "Import existing conversations", bundle: #bundle)) {
                    SettingsToggle(
                        String(localized: "Import existing conversations", bundle: #bundle), isOn: $model.importExisting
                    )
                }
                SettingsRow(String(localized: "Import new conversations automatically", bundle: #bundle)) {
                    SettingsToggle(
                        String(localized: "Import new conversations automatically", bundle: #bundle),
                        isOn: $model.autoImport)
                }
            }
            .padding(.bottom, Spacing.xl)
            HStack(spacing: Spacing.s) {
                if model.failed {
                    Image(.alert)
                        .iconSize(.small)
                        .foregroundStyle(theme.danger)
                        .help(LocalizedStringResource("The service did not take this choice", bundle: #bundle))
                        .accessibilityLabel(LocalizedStringResource("Failed", bundle: #bundle))
                }
                if model.isSending {
                    StatusIcon(.working)
                }
                SecondaryButton(String(localized: "Later", bundle: #bundle)) {
                    model.later(for: machine, socketPath: socketPath, settings: settings)
                }
                PrimaryButton(String(localized: "Continue", bundle: #bundle), isEnabled: !model.isSending) {
                    Task { await model.accept(for: machine, socketPath: socketPath, in: store, settings: settings) }
                }
            }
        }
        .padding(.top, Spacing.xl + Spacing.sm)
        .padding(.bottom, Spacing.xl)
        .padding(.horizontal, Spacing.xl + Spacing.l)
        .frame(width: Size.onboarding)
        .surface(.card)
    }
}

#Preview("Light") {
    ImportOfferView(machine: OfferedMachine(id: "mac", name: "MacBook Pro"), socketPath: "/tmp/hubloo.sock")
        .padding(Spacing.l)
        .previewEnvironment(.light)
}

#Preview("Dark") {
    ImportOfferView(machine: OfferedMachine(id: "mac", name: "MacBook Pro"), socketPath: "/tmp/hubloo.sock")
        .padding(Spacing.l)
        .previewEnvironment(.dark)
}
