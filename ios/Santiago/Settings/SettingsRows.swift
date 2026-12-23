import SwiftUI

/// The rounded coloured tile in front of a settings row (the web page's `.set-ic`): a palette colour with a white glyph, navy
/// on sun.
struct SettingIcon: View {
    let symbol: String
    var color: MapColor = .navy
    var size: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.5, weight: .semibold))
            .foregroundStyle(color.ink)
            .frame(width: size, height: size)
            .background(color.fill, in: RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A title with a smaller note under it. At the largest text sizes the tile goes and the words have the row.
struct SettingLabel: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    /// A value under the title, where there is no room at the row's end.
    var value: Text?
    var symbol: String?
    var color: MapColor = .navy
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            if let symbol, !typeSize.isAccessibilitySize { SettingIcon(symbol: symbol, color: color) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
                if let value { value.foregroundStyle(.secondary) }
            }
        }
    }
}

/// A row with a value at its end, under the title where there is no room beside it.
struct SettingValue: View {
    let title: LocalizedStringKey
    let value: Text
    var symbol: String?
    var color: MapColor = .navy

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                SettingLabel(title: title, symbol: symbol, color: color).fixedSize()
                Spacer(minLength: 8)
                value.foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            SettingLabel(title: title, value: value, symbol: symbol, color: color)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Minutes, up and down.
struct SettingStepper: View {
    let title: LocalizedStringKey
    var symbol: String?
    var color: MapColor = .navy
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1

    var body: some View {
        Stepper(value: $value, in: range, step: step) {
            SettingLabel(title: title, value: Text("\(value) min").monospacedDigit(), symbol: symbol, color: color)
                .contentTransition(.numericText(value: Double(value)))
                .animation(.snappy, value: value)
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue("\(value) min")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = min(range.upperBound, value + step)
            case .decrement: value = max(range.lowerBound, value - step)
            @unknown default: break
            }
        }
    }
}

/// A row with a switch.
struct SettingToggle: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    var symbol: String?
    var color: MapColor = .navy
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { SettingLabel(title: title, note: note, symbol: symbol, color: color) }
    }
}

/// Switches in the accent's fill, where the tint is the accent for text (lighter in the dark, so links and values read well).
struct AccentSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration).toggleStyle(.switch).tint(Palette.accent)
    }
}

extension View {
    /// The tints of a page of rows: text and symbols that can be tapped in the accent's ink, switches in its fill.
    func rowTints() -> some View { tint(Palette.accentInk).toggleStyle(AccentSwitchStyle()) }
}

/// The walking speed as the web page's slider: five stops from Slow to Fast.
struct SpeedSlider: View {
    @Binding var kmh: Double

    private var index: Int { PaceDecision.stopIndex(kmh) }
    private let stops = Settings.speedPresets

    static let notes: [LocalizedStringKey] = [
        "A careful pace, or with small children", "A stroll", "The pace timetables assume", "Walking with a purpose", "Almost a jog",
    ]

    /// The stops lie evenly, though the speeds do not.
    private var stop: Binding<Double> {
        Binding(get: { Double(index) }, set: { v in
            let to = stops[min(stops.count - 1, max(0, Int(v.rounded())))].kmh
            if to != kmh { kmh = to }
        })
    }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                Text(LocalizedStringKey(stops[index].label)).font(.title2.bold()).foregroundStyle(Palette.accentInk)
                    .contentTransition(.opacity)
                Text(Self.notes[index]).font(.footnote).foregroundStyle(.secondary)
            }
            .animation(.snappy(duration: 0.2), value: index)
            .accessibilityHidden(true)
            Slider(value: stop, in: 0...Double(stops.count - 1), step: 1) {
                Text("Walking speed")
            } minimumValueLabel: {
                Text("Slow").font(.caption).foregroundStyle(.secondary)
            } maximumValueLabel: {
                Text("Fast").font(.caption).foregroundStyle(.secondary)
            } tick: { SliderTick($0) }
                .tint(Palette.accent)
                .accessibilityValue(Text(LocalizedStringKey(stops[index].label)))
                .sensoryFeedback(.selection, trigger: index)
        }
        .padding(.vertical, 6)
    }
}
