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
        if !tracking.follows(timeline.journey.id), reminders.rules.offersLeave(timeline, now: now) {
            Button(action: toggle) {
                Text(isSet ? "Reminder set" : "Remind me")
            }
            .buttonStyle(.chip(on: isSet))
            .fixedSize()
            .accessibilityLabel(isSet ? "Reminder set: cancel it" : "Remind me when to leave")
            .alert(Text("Notifications are off"), isPresented: $isRefused) {
                Button("Settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }
                Button("Not now", role: .cancel) {}
            } message: { Text("Allow them in Settings to be reminded when to leave.") }
        }
    }

    /// (felt here: the reminder also goes by itself, once its time has come)
    private func toggle() {
        Task {
            isRefused = !(await reminders.toggleLeave(timeline, journey: app.journeys.keepable(timeline)))
            Haptics.play(isRefused ? .warning : .toggle(reminders.rules.isLeaveSet(timeline)))
        }
    }
}
