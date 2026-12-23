import SwiftUI

/// "Remind me when to leave": a notification a minute before it, while there is time for one (`TripReminders`).
struct LeaveBell: View {
    let timeline: JourneyTimeline
    let now: Double

    @Environment(ReminderCenter.self) private var reminders
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.openURL) private var openURL
    @State private var isRefused = false

    var body: some View {
        let isSet = reminders.rules.isLeaveSet(timeline)
        if !tracking.follows(timeline.journey.id), reminders.rules.offersLeave(timeline, now: now) {
            Button { Task { isRefused = !(await reminders.toggleLeave(timeline)) } } label: {
                Label(isSet ? "Reminder set" : "Remind me", systemImage: isSet ? "bell.fill" : "bell")
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.chip(on: isSet))
            .fixedSize()
            .sensoryFeedback(.selection, trigger: isSet)
            .accessibilityLabel(isSet ? "Reminder set: cancel it" : "Remind me when to leave")
            .alert(Text("Notifications are off"), isPresented: $isRefused) {
                Button("Settings") { if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) } }
                Button("Not now", role: .cancel) {}
            } message: { Text("Allow them in Settings to be reminded when to leave.") }
        }
    }
}
