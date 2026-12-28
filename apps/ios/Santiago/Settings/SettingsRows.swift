import SwiftUI

/// The symbol in front of a settings row: plain, in the colour of the words.
struct SettingIcon: View {
    let symbol: String
    @ScaledMetric(relativeTo: .body) private var width = 28.0

    var body: some View {
        Image(systemName: symbol)
            .font(.body)
            .foregroundStyle(.primary)
            .frame(width: width)
            .accessibilityHidden(true)
    }
}

/// A title with a smaller note under it. At the largest text sizes the symbol goes and the words have the row.
struct SettingLabel: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    /// A value under the title, where there is no room at the row's end.
    var value: Text?
    var symbol: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            if let symbol, !typeSize.isAccessibilitySize { SettingIcon(symbol: symbol) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(.primary)
                if let note { Text(note).font(.footnote).foregroundStyle(.secondary).wholeText() }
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

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                SettingLabel(title: title, symbol: symbol).fixedSize()
                Spacer(minLength: 8)
                value.foregroundStyle(.secondary).lineLimit(1).fixedSize()
            }
            SettingLabel(title: title, value: value, symbol: symbol)
        }
        .accessibilityElement(children: .combine)
    }
}

/// A menu of choices in a row of a list. At the accessibility sizes the system cuts the chosen one in its middle ("Not…set"): there the row is
/// written out, what is chosen under the title, and opens the same menu.
struct ChoicePicker<Value: Hashable, Title: View, Choices: View>: View {
    @Binding var selection: Value
    let chosen: Text
    @ViewBuilder let choices: Choices
    @ViewBuilder let title: Title
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if typeSize.isAccessibilitySize {
            Menu {
                Picker(selection: $selection) { choices } label: { title }.pickerStyle(.inline).labelsHidden()
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        // (colours of their own: a menu gives `.primary` in its tint)
                        title.foregroundStyle(Palette.ink)
                        chosen.foregroundStyle(Color.secondary)
                    }
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down").imageScale(.small)
                        .foregroundStyle(Color(uiColor: .tertiaryLabel)).accessibilityHidden(true)
                }
                .contentShape(Rectangle())
                .accessibilityElement(children: .combine)
            }
        } else {
            Picker(selection: $selection) { choices } label: { title }
        }
    }
}

/// Minutes, up and down.
struct SettingStepper: View {
    let title: LocalizedStringKey
    var symbol: String?
    @Binding var value: Int
    let range: ClosedRange<Int>
    var step = 1

    /// (not a trigger: "Reset all settings" changes it too)
    private var felt: Binding<Int> { Binding(get: { value }, set: { Haptics.play(.select); value = $0 }) }

    var body: some View {
        Stepper(value: felt, in: range, step: step) {
            SettingLabel(
                title: title,
                value: Text(verbatim: SwissTime.minutes(value)).monospacedDigit(),
                symbol: symbol
            )
            .contentTransition(.numericText(value: Double(value)))
            .animation(.snappy, value: value)
        }
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(Text(verbatim: SwissTime.minutes(value)))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: felt.wrappedValue = min(range.upperBound, value + step)
            case .decrement: felt.wrappedValue = max(range.lowerBound, value - step)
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
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) { SettingLabel(title: title, note: note, symbol: symbol) }
    }
}

/// The walking speed as the web page's slider: five stops from Slow to Fast.
struct SpeedSlider: View {
    @Binding var kmh: Double
    @Environment(\.dynamicTypeSize) private var typeSize

    private var index: Int { PaceDecision.stopIndex(kmh) }
    private let stops = Settings.speedPresets

    static let notes: [LocalizedStringKey] = [
        "A careful pace, or with small children", "A stroll", "The pace timetables assume", "Walking with a purpose",
        "Almost a jog",
    ]

    /// The stops lie evenly, though the speeds do not.
    private var stop: Binding<Double> {
        Binding(get: { Double(index) }, set: { v in
            let to = stops[min(stops.count - 1, max(0, Int(v.rounded())))].kmh
            if to != kmh { Haptics.play(.select); kmh = to }
        })
    }

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                Text(LocalizedStringKey(stops[index].label)).font(.title2.bold())
                    .contentTransition(.opacity)
                Text(Self.notes[index]).font(.footnote).foregroundStyle(.secondary)
            }
            .animation(.snappy(duration: 0.2), value: index)
            .accessibilityHidden(true)
            // (with very large text its ends stand under it: beside it they would leave no way to go, and break)
            let isLarge = typeSize.isAccessibilitySize
            VStack(spacing: 4) {
                Slider(value: stop, in: 0 ... Double(stops.count - 1), step: 1) {
                    Text("Walking speed")
                } minimumValueLabel: {
                    if !isLarge { end("Slow") }
                } maximumValueLabel: {
                    if !isLarge { end("Fast") }
                } tick: { SliderTick($0) }
                    .tint(Palette.accent)
                    .accessibilityValue(Text(LocalizedStringKey(stops[index].label)))
                if isLarge {
                    HStack(spacing: 12) { end("Slow"); Spacer(minLength: 0); end("Fast") }
                        .lineLimit(1).minimumScaleFactor(0.6).accessibilityHidden(true)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func end(_ word: LocalizedStringKey) -> some View {
        Text(word).font(.caption).foregroundStyle(.secondary)
    }
}

/// What the map in 3D did on this iPhone the last time, to be copied by hand: nothing is sent.
struct DiaryRow: View {
    let line: String
    @State private var isCopied = false

    var body: some View {
        Button {
            UIPasteboard.general.string = line
            Haptics.play(.success)
            withAnimation { isCopied = true }
        } label: {
            HStack(spacing: 8) {
                SettingLabel(
                    title: "Numbers of the map in 3D",
                    note: "Of the last time on this iPhone. Tap to copy; nothing is sent.",
                    value: Text(verbatim: line).font(.caption2),
                    symbol: "gauge.with.dots.needle.33percent"
                )
                Spacer(minLength: 0)
                Image(systemName: isCopied ? "checkmark" : "doc.on.doc").foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace)).accessibilityHidden(true)
            }
        }
        .tint(.primary)
    }
}
