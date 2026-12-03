import SwiftUI

/// GalleryForms shows the pieces of the search, the new session, the onboarding and the settings.
struct GalleryForms: View {
    @State private var name = "Maxime"
    @State private var key = "sk-ant-api03-3f9a"
    @State private var memory = true
    @State private var appearance = "auto"
    @State private var effort = "high"
    @State private var style = MascotStyle.standard
    @State private var isSearchFocused = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            GalleryItem("SearchField, SectionLabel, SearchResultRow, SidebarBackButton", on: .background) {
                VStack(spacing: Spacing.hairline) {
                    SearchField("Search", text: "middleware", isFocused: $isSearchFocused) { _ in }
                    SectionLabel("In conversations")
                    SearchResultRow(
                        title: "Fix the Stripe webhooks",
                        detail: [
                            HighlightedSpan("“…the signature in a "), HighlightedSpan("middleware", isMatch: true),
                            HighlightedSpan(" of its own…”"),
                        ], isSelected: true)
                    SidebarBackButton("api") {}
                }
                .frame(width: Size.sidebar)
            }
            GalleryItem("LocationButton, MenuItem, PrimaryButton") {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    HStack(spacing: Spacing.xxs) {
                        LocationButton("MacBook Pro", symbol: .laptop, help: "Machine") {}
                        LocationSeparator()
                        LocationButton("api", symbol: .folder, help: "Folder") {}
                    }
                    VStack(spacing: 0) {
                        MenuItem("api", symbol: .folder, detail: "~/dev/api", isChecked: true) {}
                        MenuItem("Downloads", symbol: .folder, detail: "~", isSelected: true) {}
                        MenuItem("Mac mini", symbol: .laptop, badge: StateBadge(.offline, label: "Offline")) {
                        }
                        .disabled(true)
                    }
                    .frame(width: Size.folderMenu)
                    PrimaryButton("Start") {}
                }
            }
            GalleryItem("MascotTile, ColorSwatch, InputField") {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    InputField("Your first name", text: $name, style: .onCard)
                    HStack(spacing: Spacing.sm) {
                        ForEach(Mascot.allCases, id: \.self) { mascot in
                            MascotTile(
                                MascotStyle(mascot: mascot, background: style.background, color: style.color),
                                isSelected: mascot == style.mascot
                            ) { style.mascot = mascot }
                        }
                    }
                    HStack(spacing: Spacing.s) {
                        ForEach(MascotBackground.allCases, id: \.self) { background in
                            ColorSwatch(
                                background.color, label: background.title, isSelected: background == style.background
                            ) { style.background = background }
                        }
                    }
                }
            }
            GalleryItem("SettingsGroup, SettingsRow, SettingsToggle, SegmentedPicker, OptionMenuButton, KeyCap") {
                SettingsGroup("Settings") {
                    SettingsRow("API key") {
                        InputField("sk-ant-…", text: $key, mono: true, isSecret: true).frame(width: Size.field)
                    }
                    SettingsRow("Auto memory") { SettingsToggle("Auto memory", isOn: $memory) }
                    SettingsRow("Theme") {
                        SegmentedPicker(
                            "Theme",
                            options: [
                                MenuOption("light", title: "Light"), MenuOption("dark", title: "Dark"),
                                MenuOption("auto", title: "Auto"),
                            ], selection: $appearance)
                    }
                    SettingsRow("Effort") {
                        OptionMenuButton(
                            [MenuOption("low", title: "Low"), MenuOption("high", title: "High")], selection: $effort)
                    }
                    SettingsRow("New session") { KeyCap("⌘N") }
                    AddRowButton("Add a Variable") {}
                }
            }
        }
    }
}
