import SwiftUI

/// GalleryForms shows the pieces of the search, the new session, the onboarding and the settings.
struct GalleryForms: View {
    @State private var query = "middleware"
    @State private var name = "Maxime"
    @State private var key = "sk-ant-api03-3f9a"
    @State private var memory = true
    @State private var appearance = "auto"
    @State private var effort = "high"
    @State private var style = MascotStyle.standard
    @FocusState private var isSearchFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            GalleryItem("SearchField, SectionLabel, SearchResultRow, SidebarBackButton", on: .background) {
                VStack(spacing: Spacing.hairline) {
                    SearchField("Rechercher", text: $query, isFocused: $isSearchFocused)
                    SectionLabel("Dans les conversations")
                    SearchResultRow(
                        title: "Fix des webhooks Stripe",
                        detail: [
                            HighlightedSpan("« …la signature dans un "), HighlightedSpan("middleware", isMatch: true),
                            HighlightedSpan(" dédié… »"),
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
                        LocationButton("api", symbol: .folder, help: "Dossier") {}
                    }
                    VStack(spacing: 0) {
                        MenuItem("api", symbol: .folder, detail: "~/dev/api", isChecked: true) {}
                        MenuItem("Downloads", symbol: .folder, detail: "~", isSelected: true) {}
                    }
                    .frame(width: Size.folderMenu)
                    PrimaryButton("Commencer") {}
                }
            }
            GalleryItem("MascotTile, ColorSwatch, InputField") {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    InputField("Ton prénom", text: $name, style: .onCard)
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
                SettingsGroup("Réglages") {
                    SettingsRow("Clé API") {
                        InputField("sk-ant-…", text: $key, mono: true, isSecret: true).frame(width: Size.field)
                    }
                    SettingsRow("Mémoire automatique") { SettingsToggle("Mémoire automatique", isOn: $memory) }
                    SettingsRow("Thème") {
                        SegmentedPicker(
                            "Thème",
                            options: [
                                MenuOption("light", title: "Clair"), MenuOption("dark", title: "Sombre"),
                                MenuOption("auto", title: "Auto"),
                            ], selection: $appearance)
                    }
                    SettingsRow("Effort") {
                        OptionMenuButton(
                            [MenuOption("low", title: "Low"), MenuOption("high", title: "High")], selection: $effort)
                    }
                    SettingsRow("Nouvelle session") { KeyCap("⌘N") }
                    AddRowButton("Ajouter une variable") {}
                }
            }
        }
    }
}
