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

