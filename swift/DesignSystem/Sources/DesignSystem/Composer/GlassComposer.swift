import SwiftUI

/// The floating bubble of the composer, in Liquid Glass. It holds whatever the composer shows: the
/// text field and its bar of settings, or a permission dock that replaces them.
public struct GlassComposer<Content: View>: View {
    let content: Content
    @Environment(\.theme) private var theme

    /// A bubble of the given content.
    public init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            content
        }
        .padding(.top, Spacing.m)
        .padding(.bottom, Spacing.sm)
        .padding(.leading, Spacing.l)
        .padding(.trailing, Spacing.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular.tint(theme.glass), in: .rect(cornerRadius: Radius.pill))
    }
}

/// The round button at the end of the bar of the composer: send, or stop while the agent works.
public struct SendButton: View {
    let isRunning: Bool
    let isEnabled: Bool
    let action: () -> Void
    @Environment(\.theme) private var theme

    /// A button that sends when enabled, or stops when the agent is running.
    public init(isRunning: Bool, isEnabled: Bool, action: @escaping () -> Void) {
        self.isRunning = isRunning
        self.isEnabled = isEnabled
        self.action = action
    }

    public var body: some View {
        let isActive = isRunning || isEnabled
        Button(action: action) {
            Image(isRunning ? .stop : .send)
                .iconSize(isRunning ? .small : .medium)
                .foregroundStyle(isActive ? theme.surface : theme.textSecondary)
                .frame(width: Size.control, height: Size.control)
                .background(isActive ? theme.textPrimary : theme.surfaceSecondary, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(.plain)
        .disabled(!isActive)
        .keyboardShortcut(isRunning ? nil : .defaultAction)
        .help(sendLabel)
        .accessibilityLabel(sendLabel)
    }

    private var sendLabel: LocalizedStringResource {
        isRunning ? LocalizedStringResource("Stop", bundle: #bundle) : LocalizedStringResource("Send", bundle: #bundle)
    }
}

// The previews and the gallery show their samples as they are.
// swiftlint:disable design_system_text
/// The sample settings of the previews and the gallery. The real ones belong to the app, which
/// gives the composer its entries.
enum ComposerSample {
    static let models = [
        MenuOption("fable-5.2", title: "Fable 5.2", section: "Provider", group: "Fable"),
        MenuOption("fable-5", title: "Fable 5", section: "Provider", group: "Fable"),
        MenuOption("opus-5.5", title: "Opus 5.5", section: "Provider", group: "Opus"),
        MenuOption("opus-5", title: "Opus 5", section: "Provider", group: "Opus"),
        MenuOption("sonnet-5.5", title: "Sonnet 5.5", section: "Provider", group: "Sonnet"),
        MenuOption("haiku-5.5", title: "Haiku 5.5", section: "Provider", group: "Haiku"),
    ]
    static let efforts = ["Low", "Medium", "High", "XHigh", "Max"].map { MenuOption($0, title: $0) }
    static let modes = ["Auto", "Plan", "Accept edits", "Bypass permissions"].map { MenuOption($0, title: $0) }
}

/// A complete composer for the previews and the gallery: the field, then the attachment, the
/// three settings and the send button.
struct ComposerSampleView: View {
    @State private var text = ""
    @State private var model = ComposerSample.models[2].id
    @State private var effort = ComposerSample.efforts[2].id
    @State private var mode = ComposerSample.modes[0].id
    let isRunning: Bool

    var body: some View {
        GlassComposer {
            ComposerInput("Write to the agent…", text: $text, isFocused: .constant(false))
            HStack(spacing: Spacing.xs) {
                PlainIconButton(.paperclip, help: "Attach") {}
                SettingChip(ComposerSample.models, selection: $model)
                SettingChip(ComposerSample.efforts, selection: $effort)
                SettingChip(ComposerSample.modes, selection: $mode)
                Spacer()
                SendButton(isRunning: isRunning, isEnabled: !text.isEmpty) {}
            }
        }
    }
}

#Preview("Light") {
    ComposerSampleView(isRunning: false).previewSurface(.light, width: Size.chat)
}

#Preview("Dark") {
    ComposerSampleView(isRunning: true).previewSurface(.dark, width: Size.chat)
}
// swiftlint:enable design_system_text
