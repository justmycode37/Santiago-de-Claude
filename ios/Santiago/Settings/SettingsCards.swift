import SwiftUI

/// The walking speed: its name, and the web's slider from Slow to Fast with five stops.
struct SpeedSlider: View {
    @Binding var kmh: Double
    /// The nearest stop while the finger is on the slider.
    @State private var near: Int?
    private let stops = Settings.speedPresets

    /// The stops lie evenly, though the speeds do not.
    private var stop: Binding<Int> {
        Binding(get: { PaceDecision.stopIndex(kmh) }, set: { if stops[$0].kmh != kmh { kmh = stops[$0].kmh } })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(LocalizedStringKey(stops[near ?? stop.wrappedValue].label)).type(17, 600, line: 22).foregroundStyle(Palette.barText).accessibilityHidden(true)
            HStack(spacing: 12) {
                end("Slow")
                SetSlider(label: Text("Walking speed"), stop: stop, names: stops.map { Text(LocalizedStringKey($0.label)) }) { near = $0 }
                end("Fast")
            }
        }
        .onChange(of: kmh) { near = nil }
    }

    private func end(_ word: LocalizedStringKey) -> some View {
        Text(word).type(15).lineLimit(1).fixedSize().foregroundStyle(Palette.barSecondary).accessibilityHidden(true)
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
            SetRow(WebIcon.K.cube.on(Palette.navy), Text("Numbers of the map in 3D"),
                   note: Text("\(Text("Of the last time on this iPhone. Tap to copy; nothing is sent."))\n\(Text(verbatim: line))")) {
                Icon(WebIcon.K.check, size: 20).foregroundStyle(Palette.accentInk).opacity(isCopied ? 1 : 0)
            }
        }
        .buttonStyle(.setRow)
    }
}
