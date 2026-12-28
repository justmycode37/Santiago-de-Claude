import SwiftUI

/// "Remind me when to leave": a notification a minute before it, while there is time for one (`TripReminders`).
struct LeaveBell: View {
    let timeline: JourneyTimeline
    let now: Double

    @Environment(AppModel.self) private var app
    @Environment(ReminderCenter.self) private var reminders
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.openURL) private var openURL
    @State private var isRefused = false

    var body: some View {
        let isSet = reminders.rules.isLeaveSet(timeline)
        if isOffered(by: reminders, tracking) {
            Button(action: toggle) {
                Text(isSet ? "Reminder set" : "Remind me")
            }
            .buttonStyle(.chip(on: isSet, haptic: nil))
            .fixedSize()
            .accessibilityLabel(isSet ? "Reminder set: cancel it" : "Remind me when to leave")
            .alert(Text("Notifications are off"), isPresented: $isRefused) {
                Button("Settings") {
                    if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                }
                Button("Not now", role: .cancel) {}
            } message: { Text("Allow them in Settings to be reminded when to leave.") }
        }
    }

    /// While there is time for one, and the journey is not followed yet.
    func isOffered(by reminders: ReminderCenter,
                   _ tracking: TrackingStore) -> Bool
    {
        !tracking.follows(timeline.journey.id) && reminders.rules.offersLeave(
            timeline,
            now: now
        )
    }

    /// (felt here: the reminder also goes by itself, once its time has come)
    private func toggle() {
        Task {
            isRefused = !(await reminders.toggleLeave(timeline, journey: app.journeys.keepable(timeline)))
            Haptics.play(isRefused ? .warning : .toggle(reminders.rules.isLeaveSet(timeline)))
        }
    }
}

/// On Now: the reminders that are set, also for a trip whose page is closed. A tap opens the trip, the ✕ takes the reminder back.
struct LeaveReminders: View {
    let now: Double

    @Environment(ReminderCenter.self) private var reminders
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        // (what is followed is in the strip)
        let followed = tracking.trip
        ForEach(reminders.rules.waiting(now: now).filter { followed.map($0.isOf) != true }, id: \.trip) { l in
            let time = Guidance.clock(l.at)
            QuietRow(
                symbol: l.trouble == nil ? "bell" : "exclamationmark.triangle",
                title: l.trouble.map { Text(verbatim: TripReminders.title($0)) } ?? Text("Reminder set"),
                detail: Text(line: [
                    l.destination,
                    l.trouble != nil || l.isSnoozed == true ? time : String(localized: "Leave at \(time)")
                ].filter { !$0.isEmpty }.joined(separator: " · ")),
                putAway: {
                    withAnimation(.smooth) { reminders.takeBack(l) }
                    Haptics.play(.toggle(false))
                },
                putAwayLabel: "Reminder set: cancel it"
            ) { reminders.open(l) }
        }
    }
}
