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
            .buttonStyle(.chip(on: isSet, haptic: nil))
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

/// In the home sheet: the reminders that are set, also for a trip that is closed. A tap opens the trip, the ✕ takes the reminder back.
struct LeaveReminders: View {
    let isOnShow: Bool

    @Environment(ReminderCenter.self) private var reminders
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        // (each goes by itself as its time comes)
        MinuteView(isOn: isOnShow, goes: reminders.rules.waiting(now: AppClock.now.timeIntervalSince1970).map { Date(timeIntervalSince1970: $0.at) }) { now in
            VStack(alignment: .leading, spacing: 0) { rows(now.timeIntervalSince1970) }
        }
    }

    private func rows(_ now: Double) -> some View {
        // (what is followed is in the bar at the top)
        let followed = tracking.trip
        return ForEach(reminders.rules.waiting(now: now).filter { followed.map($0.isOf) != true }, id: \.trip) { l in
            let time = SwissTime.clock(UInt32(l.at))
            QuietRow(symbol: l.trouble == nil ? "bell" : "exclamationmark.triangle", title: l.trouble.map { Text(verbatim: TripReminders.title($0)) } ?? Text("Reminder set"),
                     detail: Text(line: [l.destination, l.trouble != nil || l.isSnoozed == true ? time : String(localized: "Leave at \(time)")].filter { !$0.isEmpty }.joined(separator: " · ")),
                     putAway: {
                         withAnimation(.smooth) { reminders.takeBack(l) }
                         Haptics.play(.toggle(false))
                     }, putAwayLabel: "Reminder set: cancel it") { reminders.open(l) }
        }
    }
}

/// One line that offers something, without a card's weight. `putAway`: a ✕ at its end, for who does not want it.
private struct QuietRow: View {
    let symbol: String
    let title: Text
    var detail: Text?
    var putAway: (() -> Void)?
    var putAwayLabel: LocalizedStringKey = "Don’t show this again"
    let action: () -> Void

    var body: some View {
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 14) {
                    Image(symbol: symbol).font(.system(size: 20)).frame(width: 30).accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        title.font(.body.weight(.medium))
                        if let detail { detail.font(.subheadline).foregroundStyle(.secondary) }
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if putAway == nil { Image(systemName: "chevron.forward").font(.footnote.weight(.medium)).foregroundStyle(.tertiary).accessibilityHidden(true) }
                }
                .padding(.vertical, 8)
                .frame(minHeight: 56)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isButton)
            if let putAway {
                Button(action: putAway) {
                    Image(systemName: "xmark").font(.footnote.weight(.medium)).foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(PressFade())
                .padding(.trailing, -15) // (its ✕ stands where the others have their arrow)
                .accessibilityLabel(putAwayLabel)
            }
        }
        .padding(.horizontal, 18)
    }
}
