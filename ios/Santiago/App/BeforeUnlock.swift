import SwiftUI
import UserNotifications
import WidgetKit

/// What the app is made of: it reads what is kept on the device, so it is made only once that can be read (`WhenUnlocked`).
final class AppParts {
    let app: AppModel
    /// (made here and not by a view: iOS may start the app in the background, for a button of the Live Activity)
    let live: LiveServices
    let search = SearchStore()

    init() {
        app = AppModel()
        live = LiveServices(app: app)
        OutsideStore.shared.lock?.leave()
    }
}

/// Stands in for the stores while the iPhone has not been unlocked since its restart: what can be answered without them is, and the rest
/// waits. It reads and writes nothing of what is kept.
final class BeforeUnlock: NSObject, UNUserNotificationCenterDelegate {
    private let start: WhenUnlocked<AppParts>

    init(_ start: WhenUnlocked<AppParts>) {
        self.start = start
        super.init()
        // (the stores take these over as they are made)
        UNUserNotificationCenter.current().delegate = self
        TripActivityActions.end = {
            Task { await start.ready().live.tracking.forget() } // (or the trip would be offered again, and its alarms come)
            await TripActivity.endOrphans()
        }
        TripActivityActions.next = { await TripActivity.markOrphans() }
        Task {
            _ = await start.ready()
            // (they had no words and no places to show)
            WidgetCenter.shared.reloadAllTimelines()
            ControlCenter.shared.reloadAllControls()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent n: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .sound, .list] }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        nonisolated(unsafe) let content = r.notification.request.content
        let id = r.actionIdentifier
        await MainActor.run { self.answer(content, id) }
    }

    private func answer(_ content: UNNotificationContent, _ id: String) {
        guard start.value == nil, id == ReminderCenter.Action.snooze.rawValue else {
            Task { await start.ready().live.reminders.answer(content, id) }
            return
        }
        // ("5 more minutes" cannot wait for the unlock: the same reminder again, with all that it carries)
        guard let again = content.mutableCopy() as? UNMutableNotificationContent else { return }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: TripReminders.leaveID, content: again,
                                                                     trigger: UNTimeIntervalNotificationTrigger(timeInterval: TripReminders.snoozeS, repeats: false)))
    }
}

/// The screen for the moment between the unlock and the first page, in an app that was started before: as empty as the launch screen.
struct BeforeUnlockScreen: View {
    let start: WhenUnlocked<AppParts>
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color(.systemBackground).ignoresSafeArea()
            if start.isStuck {
                Text("Santiago cannot read your data yet. Close the app and open it again.")
                    .multilineTextAlignment(.center)
                    .padding(32)
            }
        }
        .onChange(of: phase, initial: true) { _, _ in start.look() }
        // (what they tapped to come here is not lost)
        .onOpenURL { if let link = AppLink($0) { AppRouter.shared.open(link) } }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { if let link = $0.webpageURL.flatMap(AppLink.init) { AppRouter.shared.open(link) } }
        .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in Task { await start.ready().live.openTracking() } }
    }
}
