import SwiftUI

/// The tokens: text styles, colors of the theme, spacings, radii and icon sizes.
struct GalleryTokens: View {
    @Environment(\.theme) private var theme

    private var swatches: [(String, Color)] {
        [
            ("background", theme.background), ("surface", theme.surface), ("surfaceSecondary", theme.surfaceSecondary),
            ("textPrimary", theme.textPrimary), ("textSecondary", theme.textSecondary), ("accent", theme.accent),
            ("accentFill", theme.accentFill), ("activeOutline", theme.activeOutline), ("groupFill", theme.groupFill),
            ("groupShownFill", theme.groupShownFill), ("dropFill", theme.dropFill),
            ("dropRefusedFill", theme.dropRefusedFill), ("success", theme.success),
            ("attention", theme.attention),
            ("attentionText", theme.attentionText), ("danger", theme.danger), ("dangerFill", theme.dangerFill),
            ("merged", theme.merged),
            ("addition", theme.addition), ("removal", theme.removal), ("additionBackground", theme.additionBackground),
            ("removalBackground", theme.removalBackground), ("fill", theme.fill), ("hoverFill", theme.hoverFill),
            ("solidFill", theme.solidFill), ("strongFill", theme.strongFill),
            ("surfaceSecondaryHover", theme.surfaceSecondaryHover), ("textPrimaryHover", theme.textPrimaryHover),
            ("accentFillHover", theme.accentFillHover), ("dangerFillHover", theme.dangerFillHover),
            ("separator", theme.separator),
            ("userBubble", theme.userBubble), ("menu", theme.menu),
        ]
    }

    private let spacings = [
        Spacing.hairline, Spacing.xxxs, Spacing.inset, Spacing.xxs, Spacing.xs, Spacing.s, Spacing.sm, Spacing.m,
        Spacing.l,
        Spacing.xl,
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            GalleryItem("Text styles") {
                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text(verbatim: "Title · Auth in a middleware").textStyle(.title)
                    Text(verbatim: "Section title · Session").textStyle(.sectionTitle)
                    Text(verbatim: "Heading · Limits").textStyle(.heading)
                    Text(verbatim: "Text · First I look at how the auth is done.").textStyle(.text)
                    Text(verbatim: "Subtitle · 2 min ago").textStyle(.subtitle)
                    Text(verbatim: "Mono · feat/auth-middleware").textStyle(.mono)
                }
            }
            GalleryItem("Colors") {
                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: Spacing.s), count: 3), spacing: Spacing.s
                ) {
                    ForEach(swatches, id: \.0) { name, color in
                        HStack(spacing: Spacing.xs) {
                            RoundedRectangle(cornerRadius: Radius.tight)
                                .fill(color)
                                .frame(width: Size.swatch, height: Size.swatch)
                                .elevation(.raised)
                            Text(name).textStyle(.subtitle).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
            GalleryItem("Cards: the active chat of a group outlined") {
                HStack(spacing: Spacing.s) {
                    ForEach([true, false], id: \.self) { isActive in
                        Text(verbatim: isActive ? "Active" : "Idle")
                            .textStyle(.subtitle)
                            .frame(maxWidth: .infinity, minHeight: Size.largeAvatar)
                            .surface(.card)
                            .activeOutline(isActive)
                    }
                }
                .padding(Spacing.s)
                .background(theme.background)
            }
            GalleryItem("DropZone") {
                HStack(spacing: Spacing.s) {
                    DropZone("Add to group")
                    DropZone("No room", isRefused: true)
                }
                .frame(height: Size.largeAvatar)
            }
            GalleryItem("Spacings, radii, icons") {
                HStack(alignment: .bottom, spacing: Spacing.l) {
                    ForEach(spacings, id: \.self) { size in
                        Rectangle().fill(theme.accent).frame(width: size, height: size)
                    }
                    ForEach([Radius.tight, Radius.small, Radius.well, Radius.card, Radius.pill], id: \.self) { radius in
                        RoundedRectangle(cornerRadius: radius)
                            .fill(theme.surfaceSecondary)
                            .frame(width: Size.largeAvatar, height: Size.largeAvatar)
                    }
                    ForEach(IconSize.allCases, id: \.self) { size in
                        Image(.folder).iconSize(size).foregroundStyle(theme.textSecondary)
                    }
                }
            }
        }
    }
}

/// The states and the small controls.
struct GalleryStatus: View {
    var body: some View {
        GalleryItem(
            "StatusIcon, ConnectionIcon, Spinner, PlainIconButton, SquareIconButton, ExternalLinkButton, PullRequestIcon, "
                + "ActionButton, JobProgressLine, ReadOnlyMark"
        ) {
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack(spacing: Spacing.l) {
                    ForEach(ActivityStatus.allCases, id: \.self) { StatusIcon($0, size: .medium) }
                }
                HStack(spacing: Spacing.l) {
                    ForEach(ConnectionStatus.allCases, id: \.self) { ConnectionIcon($0) }
                }
                HStack(spacing: Spacing.l) {
                    ForEach(IconSize.allCases, id: \.self) { Spinner(size: $0) }
                    PlainIconButton(.paperclip, help: "Attach") {}
                    SquareIconButton(.plus, help: "New session (⌘N)") {}
                    SquareIconButton(.inspector, help: "Show inspector (⌥⌘I)", isOnCard: true) {}
                    ExternalLinkButton {}
                    ForEach(PullRequestState.allCases, id: \.self) { PullRequestIcon($0, size: .medium) }
                }
                HStack(spacing: Spacing.xs) {
                    ActionButton("Push", style: .primary) {}
                    ActionButton("Rerun") {}
                    ActionButton("Cancel", style: .destructive) {}
                    ActionButton("Push", style: .primary, isRunning: true) {}
                }
                HStack(spacing: Spacing.l) {
                    JobProgressLine(status: .working, done: 640, total: 1240, failed: 3)
                    ReadOnlyMark(help: "Read only")
                }
            }
        }
    }
}

/// The avatars, in every color and without a name.
struct GalleryAvatars: View {
    var body: some View {
        GalleryItem("Avatar") {
            VStack(alignment: .leading, spacing: Spacing.m) {
                HStack(spacing: Spacing.m) {
                    Avatar(name: "Maxime", color: .standard, size: Size.welcomeAvatar)
                    Avatar(name: "Maxime", color: .standard, size: Size.largeAvatar)
                    Avatar(name: "", color: .standard, size: Size.largeAvatar)
                }
                HStack(spacing: Spacing.s) {
                    ForEach(AvatarColor.allCases, id: \.self) { color in
                        Avatar(name: "Maxime", color: color)
                    }
                }
            }
        }
    }
}
