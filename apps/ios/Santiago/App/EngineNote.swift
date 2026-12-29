import SwiftUI

/// Under a trip that waits: the timetable is on its way, and how far it is.
struct EngineProgress: View {
    let stand: EngineStand

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                ProgressView()
                Text(verbatim: stand.text ?? "").foregroundStyle(.secondary).monospacedDigit()
            }
            if case .loading(let part?) = stand { ProgressView(value: part).tint(Palette.accentInk) }
        }
        .font(.subheadline)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

/// In place of the journeys: why this device cannot plan now, what helps, and what is still possible.
struct EngineNote: View {
    let stand: EngineStand
    @Environment(AppModel.self) private var app

    var body: some View {
        if stand.isComing {
            EngineProgress(stand: stand)
        } else if let text = stand.text {
            SheetNote(
                verbatim: text,
                detail: stand.stillWorks.map { Text(verbatim: $0) },
                symbol: stand.symbol
            ) {
                if let button = stand
                    .button { Button { app.engine.act(on: stand) } label: { Text(verbatim: button) }.mainButton() }
            }
        }
    }
}

/// The same above the cards of the Now page, once for all of them and for the departures from here.
struct EngineLine: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let stand = app.engine.stand
        if let text = stand.text, stand != .opening {
            VStack(alignment: .leading, spacing: 8) {
                QuietLine(
                    text: Text(verbatim: [text, stand.lacks].compactMap(\.self).joined(separator: " "))
                        .monospacedDigit(),
                    symbol: stand.symbol
                )
                if let button = stand
                    .button { Button { app.engine.act() } label: { Text(verbatim: button) }.buttonStyle(.chip()) }
            }
            .padding(.bottom, 4)
        }
    }
}

private extension EngineStand {
    var symbol: String {
        switch self {
        case .loading, .opening, .heldBack, .waysComing, .waysHeldBack: "arrow.down.circle"
        case .noStorage: "internaldrive"
        case .offline: "wifi.exclamationmark"
        default: "exclamationmark.triangle"
        }
    }
}
