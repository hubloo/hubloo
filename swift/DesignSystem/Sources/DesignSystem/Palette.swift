/// A value for each appearance, kept as raw components so a test can measure the contrasts.
struct Swatch: Sendable, Equatable {
    let light: RGBA
    let dark: RGBA

    init(light: UInt32, lightOpacity: Double = 1, dark: UInt32, darkOpacity: Double = 1) {
        self.light = RGBA(rgb: light, opacity: lightOpacity)
        self.dark = RGBA(rgb: dark, opacity: darkOpacity)
    }
}

/// The raw values of the roles of a theme. The texts reach a contrast of 4.5 on every surface they
/// are laid on, selected rows included; the greys stay close to the ones of macOS.
struct Palette: Sendable {
    var background: Swatch
    var surface: Swatch
    var surfaceSecondary: Swatch
    var surfaceSecondaryHover: Swatch
    var textPrimary: Swatch
    var textPrimaryHover: Swatch
    var textSecondary: Swatch
    var accent: Swatch
    var accentFill: Swatch
    var accentFillHover: Swatch
    var activeOutline: Swatch
    var groupFill: Swatch
    var groupShownFill: Swatch
    var dropFill: Swatch
    var dropRefusedFill: Swatch
    var accentText: Swatch
    var success: Swatch
    var attention: Swatch
    var attentionText: Swatch
    var danger: Swatch
    var dangerFill: Swatch
    var dangerFillHover: Swatch
    var merged: Swatch
    var mergedText: Swatch
    var addition: Swatch
    var removal: Swatch
    var additionBackground: Swatch
    var removalBackground: Swatch
    var surfaceWell: Swatch
    var fill: Swatch
    var hoverFill: Swatch
    var solidFill: Swatch
    var strongFill: Swatch
    var segmentSelected: Swatch
    var separator: Swatch
    var menu: Swatch
    var userBubble: Swatch
    var glass: Swatch
    var highlight: Swatch
    var onAccent: Swatch
    var actionNeutral: Swatch
    var shadow: Swatch
    var cardShadow: Swatch
    var syntaxKeyword: Swatch
    var syntaxString: Swatch
    var syntaxNumber: Swatch
    var syntaxComment: Swatch
    var syntaxType: Swatch
    var syntaxFunction: Swatch
    var syntaxProperty: Swatch
    var syntaxMeta: Swatch
    var rule: Swatch
    var chartSeries1: Swatch
    var chartSeries2: Swatch
    var chartSeries3: Swatch
    var chartSeries4: Swatch

    static let standard = Palette(
        background: Swatch(light: 0xF2F2F5, dark: 0x18181B),
        surface: Swatch(light: 0xFFFFFF, dark: 0x1E1E21),
        surfaceSecondary: Swatch(light: 0xF3F3F5, dark: 0x2A2A2E),
        // The greys go toward the text under the pointer, as far as the grey text on them still reads.
        surfaceSecondaryHover: Swatch(light: 0xE1E1E4, dark: 0x313135),
        textPrimary: Swatch(light: 0x1D1D1F, dark: 0xECECEE),
        textPrimaryHover: Swatch(light: 0x000000, dark: 0xD2D2D6),
        textSecondary: Swatch(light: 0x636366, dark: 0x98989D),
        accent: Swatch(light: 0x0A84FF, dark: 0x5E9EFF),
        accentFill: Swatch(light: 0x0064D2, dark: 0x2563D9),
        accentFillHover: Swatch(light: 0x0056B5, dark: 0x1F54BA),
        // The accent, faint: it tells the active chat of a group without framing it.
        activeOutline: Swatch(light: 0x0A84FF, lightOpacity: 0.45, dark: 0x5E9EFF, darkOpacity: 0.5),
        // Between the fill under the pointer and the fill of a selected row, which shows inside it.
        groupFill: Swatch(light: 0x000000, lightOpacity: 0.03, dark: 0xFFFFFF, darkOpacity: 0.035),
        groupShownFill: Swatch(light: 0x0A84FF, lightOpacity: 0.07, dark: 0x5E9EFF, darkOpacity: 0.1),
        dropFill: Swatch(light: 0x0A84FF, lightOpacity: 0.12, dark: 0x5E9EFF, darkOpacity: 0.16),
        dropRefusedFill: Swatch(light: 0xE5484D, lightOpacity: 0.12, dark: 0xF85149, darkOpacity: 0.16),
        accentText: Swatch(light: 0x005BC0, dark: 0x5E9EFF),
        success: Swatch(light: 0x30A14E, dark: 0x30D158),
        attention: Swatch(light: 0xFF9F0A, dark: 0xFF9F0A),
        attentionText: Swatch(light: 0xA84E00, dark: 0xFF9F0A),
        danger: Swatch(light: 0xE5484D, dark: 0xF85149),
        dangerFill: Swatch(light: 0xD1242F, dark: 0xDA3633),
        dangerFillHover: Swatch(light: 0xB41C26, dark: 0xBD2C2A),
        merged: Swatch(light: 0x8250DF, dark: 0xA371F7),
        mergedText: Swatch(light: 0x7038D0, dark: 0xB083F9),
        addition: Swatch(light: 0x16702F, dark: 0x3FB950),
        removal: Swatch(light: 0xB42318, dark: 0xFF6B61),
        additionBackground: Swatch(light: 0xE8F7EC, dark: 0x3FB950, darkOpacity: 0.13),
        removalBackground: Swatch(light: 0xFDECEC, dark: 0xF85149, darkOpacity: 0.13),
        surfaceWell: Swatch(light: 0xFFFFFF, dark: 0x1E1E21),
        fill: Swatch(light: 0x000000, lightOpacity: 0.07, dark: 0xFFFFFF, darkOpacity: 0.08),
        hoverFill: Swatch(light: 0x000000, lightOpacity: 0.035, dark: 0xFFFFFF, darkOpacity: 0.04),
        // The fill over the background, opaque, so it shows the same on a card.
        solidFill: Swatch(light: 0xE1E1E4, dark: 0x2A2A2D),
        strongFill: Swatch(light: 0xC8C8CC, dark: 0x48484C),
        segmentSelected: Swatch(light: 0xFFFFFF, dark: 0x3A3A3E),
        separator: Swatch(light: 0xECECEF, dark: 0x2C2C30),
        menu: Swatch(light: 0xFFFFFF, dark: 0x2A2A2E),
        userBubble: Swatch(light: 0xF2F2F5, dark: 0x2A2A2F),
        glass: Swatch(light: 0xFFFFFF, lightOpacity: 0.35, dark: 0x323237, darkOpacity: 0.35),
        highlight: Swatch(light: 0xFFCC00, lightOpacity: 0.35, dark: 0xFFCC00, darkOpacity: 0.35),
        onAccent: Swatch(light: 0xFFFFFF, dark: 0xFFFFFF),
        actionNeutral: Swatch(light: 0x636366, dark: 0x5A5A5E),
        shadow: Swatch(light: 0x000000, lightOpacity: 0.12, dark: 0x000000, darkOpacity: 0.35),
        cardShadow: Swatch(light: 0x000000, lightOpacity: 0.04, dark: 0x000000, darkOpacity: 0),
        syntaxKeyword: Swatch(light: 0xCF222E, dark: 0xFF7B72),
        syntaxString: Swatch(light: 0x0A3069, dark: 0xA5D6FF),
        syntaxNumber: Swatch(light: 0x0550AE, dark: 0x79C0FF),
        syntaxComment: Swatch(light: 0x6E7781, dark: 0x8B949E),
        syntaxType: Swatch(light: 0x953800, dark: 0xFFA657),
        syntaxFunction: Swatch(light: 0x8250DF, dark: 0xD2A8FF),
        syntaxProperty: Swatch(light: 0x116329, dark: 0x7EE787),
        syntaxMeta: Swatch(light: 0x0550AE, dark: 0x79C0FF),
        rule: Swatch(light: 0xD0D7DE, dark: 0x3D444D),
        // The series of a chart, on the grey of a card: each reaches 3 to 1 on it, and every pair
        // stays apart for a reader blind to red or green, the dark magenta and teal just enough
        // with the names of the series beside them.
        chartSeries1: Swatch(light: 0x0A6FD9, dark: 0x3D8BFF),
        chartSeries2: Swatch(light: 0xD9580D, dark: 0xE0742A),
        chartSeries3: Swatch(light: 0x00997A, dark: 0x26B5A0),
        chartSeries4: Swatch(light: 0xA83C8C, dark: 0xC9509A)
    )
}
