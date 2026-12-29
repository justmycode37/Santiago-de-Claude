import SwiftUI

/// On Now in the evening: "Last way home · Leave by 00:06", and a bell to be reminded of it with the app closed. A tap plans the trip.
struct LastWayRow: View {
    let now: Double

    @Environment(LastWayStore.self) private var store: LastWayStore?
    @Environment(ReminderCenter.self) private var reminders
    @Environment(\.openURL) private var openURL
    @State private var isRefused = false

    var body: some View {
        if let store, let l = store.here {
            HStack(spacing: 0) {
                QuietRow(
                    symbol: AppSymbol.house,
                    title: Text("Last way home"),
                    detail: Text(line: [l.text(now: now), NowOption.note(guess: l.guess, unchecked: l.unchecked)]
                        .compactMap(\.self).joined(separator: " · ")).monospacedDigit(),
                    hasArrow: !hasBell(l)
                ) { store.open() }
                if hasBell(l) { bell(l).padding(.trailing, 18) }
            }
            .alert(Text("Notifications are off"), isPresented: $isRefused) {
                Button("Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
                Button("Not now", role: .cancel) {}
            } message: { Text("Allow them in Settings to be reminded when to leave.") }
        }
    }

    private var isSet: Bool { reminders.lastWay.map { $0.comes > now } == true && !reminders.isDenied }
    private func hasBell(_ l: LastWay) -> Bool {
        isSet || LastWayReminder.isOffered(l, now: now)
    }

    private func bell(_ l: LastWay) -> some View {
        Button { toggle(l) } label: { Text(isSet ? "Reminder set" : "Remind me") }
            .buttonStyle(.chip(on: isSet, haptic: nil))
            .fixedSize()
            .accessibilityLabel(isSet ? "Reminder set for the last way home: cancel it" :
                "Remind me of the last way home")
    }

    private func toggle(_ l: LastWay) {
        if isSet { reminders.dropLastWay(); Haptics.play(.toggle(false)); return }
        Task {
            isRefused = !(await reminders.remind(of: l))
            Haptics.play(isRefused ? .warning : .toggle(true))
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
