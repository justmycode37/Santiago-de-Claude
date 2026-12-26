import SwiftUI

/// In the home sheet in the evening (`lastWay` of src/app/last-way-home.ts): "Last way home   Leave by 00:06". A tap plans the trip.
struct LastWayRow: View {
    let isOnShow: Bool
    @Environment(LastWayStore.self) private var store: LastWayStore?

    var body: some View {
        if let store, let l = store.here {
            MinuteView(isOn: isOnShow, goes: store.goes) { date in
                let now = date.timeIntervalSince1970
                Button { store.open() } label: {
                    HStack(spacing: 10) {
                        Icon(WebIcon.K.shelter, size: 18)
                        Text("Last way home").frame(maxWidth: .infinity, alignment: .leading)
                        Text(verbatim: l.text(now: now)).type(15, 700).monospacedDigit().foregroundStyle(l.isNear(now: now) ? Palette.warn : Palette.barText)
                    }
                    .type(15)
                    .foregroundStyle(Palette.barSecondary)
                    .padding(.horizontal, 18)
                    .padding(.top, 4)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.row(bleed: 0))
            }
        }
    }
}

private extension LastWay {
    func text(now: Double) -> String {
        switch says(now: now) {
        case .leaveBy(let t): String(localized: "Leave by \(Guidance.clock(t))")
        case .leaveIn(let m): String(localized: "Leave in \(SwissTime.shortDuration(m * 60))")
        case .leaveNow: String(localized: "Time to leave")
        case .left(let t): String(localized: "Left at \(Guidance.clock(t))")
        }
    }
}
