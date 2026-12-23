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
    var symbol: String?
    var color: MapColor = .navy
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            if let symbol, !typeSize.isAccessibilitySize { SettingIcon(symbol: symbol, color: color) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary) }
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
            VStack(alignment: .leading, spacing: 2) {
                SettingLabel(title: title, symbol: symbol, color: color)
                value.foregroundStyle(.secondary)
            }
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
            SettingValue(title: title, value: Text("\(value) min").monospacedDigit(), symbol: symbol, color: color)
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

/// The walking speed as the web page's slider: five stops from Slow to Fast, a tap or a drag picks the nearest.
struct SpeedSlider: View {
    @Binding var kmh: Double
    @State private var lastIndex = -1

    private var index: Int { PaceDecision.stopIndex(kmh) }
    private let stops = Settings.speedPresets

    static let notes: [LocalizedStringKey] = [
        "A careful pace, or with small children", "A stroll", "The pace timetables assume", "Walking with a purpose", "Almost a jog",
    ]

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                Text(LocalizedStringKey(stops[index].label)).font(.title2.bold()).foregroundStyle(Palette.accentInk)
                Text(Self.notes[index]).font(.footnote).foregroundStyle(.secondary)
            }
            HStack(spacing: 10) {
                Text("Slow").font(.caption).foregroundStyle(.secondary)
                track
                Text("Fast").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Walking speed")
        .accessibilityValue(Text(LocalizedStringKey(stops[index].label)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: set(index + 1)
            case .decrement: set(index - 1)
            @unknown default: break
            }
        }
    }

    private var track: some View {
        GeometryReader { geo in
            let knob: CGFloat = 28, width = max(geo.size.width - knob, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color(.tertiarySystemFill)).frame(height: 8)
                Capsule().fill(Palette.accent).frame(width: width * CGFloat(index) / CGFloat(stops.count - 1) + knob / 2, height: 8)
                ForEach(stops.indices, id: \.self) { i in
                    Circle().fill(i <= index ? Color.white.opacity(0.9) : Color(.systemGray3)).frame(width: 5, height: 5)
                        .offset(x: knob / 2 + width * CGFloat(i) / CGFloat(stops.count - 1) - 2.5)
                }
                Circle().fill(Color.white).overlay(Circle().strokeBorder(Palette.accent, lineWidth: 3))
                    .frame(width: knob, height: knob).shadow(color: .black.opacity(0.2), radius: 2, y: 1)
                    .offset(x: width * CGFloat(index) / CGFloat(stops.count - 1))
            }
            .frame(height: 32)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let f = min(1, max(0, (g.location.x - knob / 2) / width))
                set(Int((f * CGFloat(stops.count - 1)).rounded()))
            })
        }
        .frame(height: 32)
    }

    private func set(_ i: Int) {
        let i = min(stops.count - 1, max(0, i))
        guard stops[i].kmh != kmh else { return }
        kmh = stops[i].kmh
        UISelectionFeedbackGenerator().selectionChanged()
    }
}
