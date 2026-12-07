#if os(macOS)
    import AppKit

    extension FormRow {
        /// What the poster draws of the field, where `FormCardView` puts its views: its label, its
        /// control showing its value, and its hint or what keeps it from being sent. Nothing of it
        /// is selected nor clicked: the view hosted over it takes the clicks.
        func posterItems(fonts: FormFonts, locale: Locale) -> [DrawItem] {
            var items: [DrawItem] = [.text(label, origin: labelOrigin, clip: nil)]
            switch (field.kind, style) {
            case (.text(let text, let placeholder, _), .field(let lines)):
                items += fieldItems(text, placeholder: placeholder, lines: lines, fonts: fonts)
            case (.number(let text, _, _, _), .field):
                items += fieldItems(text, placeholder: nil, lines: 1, fonts: fonts)
            case (.choice(let selected, let options), .segments):
                items += segmentItems(selected, options: options, fonts: fonts)
            case (.choice(let selected, _), .menu):
                items += menuItems(selected, fonts: fonts, locale: locale)
            case (.toggle(let isOn), .toggle):
                items += toggleItems(isOn)
            default:
                break
            }
            if let note { items.append(.text(note, origin: noteOrigin, clip: nil)) }
            return items
        }

        /// A field of text on the card color, its text or its grey placeholder inside.
        private func fieldItems(_ text: String, placeholder: String?, lines: Int, fonts: FormFonts) -> [DrawItem] {
            var items: [DrawItem] = [.fill(control, radius: Radius.tight, color: .surface)]
            let shown = text.isEmpty ? placeholder ?? "" : text
            guard !shown.isEmpty else { return items }
            let inner = control.insetBy(dx: Spacing.s, dy: Spacing.xxs)
            let block = TextBlock(
                fonts.value(shown, isPlaceholder: text.isEmpty), width: max(inner.width, 1), maximumLines: lines,
                lineBreak: .byTruncatingTail, selectable: false)
            items.append(.text(block, origin: inner.origin, clip: inner))
            return items
        }

        /// The track of the segments, the chosen one raised.
        private func segmentItems(_ selected: String?, options: [String], fonts: FormFonts) -> [DrawItem] {
            var items: [DrawItem] = [.fill(control, radius: Radius.small, color: .surface)]
            for (option, frame) in zip(options, segments(count: options.count)) {
                let isSelected = option == selected
                if isSelected { items.append(.fill(frame, radius: Radius.tight, color: .surfaceSecondary)) }
                let block = TextBlock(
                    fonts.attributed(
                        option, font: isSelected ? fonts.segmentFont : fonts.noteFont,
                        color: isSelected ? .textPrimary : .textSecondary),
                    width: frame.width, maximumLines: 1, lineBreak: .byTruncatingTail, selectable: false)
                let origin = CGPoint(x: frame.midX - block.size.width / 2, y: frame.midY - block.size.height / 2)
                items.append(.text(block, origin: origin, clip: nil))
            }
            return items
        }

        /// The face of a popup: the option chosen, or a grey "Choose…", then a chevron.
        private func menuItems(_ selected: String?, fonts: FormFonts, locale: Locale) -> [DrawItem] {
            let icon = IconSize.small.points
            let block = TextBlock(
                fonts.attributed(
                    selected ?? FormFonts.choose(locale: locale), font: fonts.menuFont,
                    color: selected == nil ? .textSecondary : .textPrimary),
                width: max(control.width - Spacing.sm * 2 - Spacing.xs - icon, 1), maximumLines: 1,
                lineBreak: .byTruncatingTail, selectable: false)
            let face = CGRect(
                x: control.minX, y: control.minY,
                width: min(control.width, block.size.width + Spacing.xs + icon + Spacing.sm * 2),
                height: control.height)
            let chevron = CGRect(
                x: face.minX + Spacing.sm + block.size.width + Spacing.xs, y: face.minY, width: icon,
                height: face.height)
            return [
                .fill(face, radius: Radius.tight, color: .surface),
                .text(
                    block, origin: CGPoint(x: face.minX + Spacing.sm, y: face.midY - block.size.height / 2), clip: nil),
                .symbol(.chevronDown, frame: chevron, size: .small, color: .textSecondary, rotation: 0),
            ]
        }

        /// A switch, green and its knob at its end when on, grey and its knob at its start when off.
        private func toggleItems(_ isOn: Bool) -> [DrawItem] {
            let size = FormFonts.switchSize
            let track = CGRect(
                x: control.minX, y: control.midY - size.height / 2, width: size.width, height: size.height)
            let diameter = size.height - Spacing.hairline * 2
            let knob = CGRect(
                x: isOn ? track.maxX - Spacing.hairline - diameter : track.minX + Spacing.hairline,
                y: track.midY - diameter / 2, width: diameter, height: diameter)
            return [
                .fill(track, radius: track.height / 2, color: isOn ? .success : .strongFill),
                .fill(knob, radius: diameter / 2, color: .onAccent),
            ]
        }
    }
#endif
