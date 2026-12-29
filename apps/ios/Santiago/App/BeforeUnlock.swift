import SwiftUI
import UserNotifications
import WidgetKit

/// What the app is made of: it reads what is kept on the device, so it is made only once that can be read (`WhenUnlocked`).
final class AppParts {
    let app: AppModel
    /// (made here and not by a view: iOS may start the app in the background, for a button of the Live Activity)
    let live: LiveServices
    let search = SearchStore()
    let lastWay: LastWayStore
    let now: NowHome
    /// What the Apple Watch is told; nil: the app comes without the watch app (docs/watch.md).
    let watch: WatchTeller?
    private let givesBack = GivesBack.listen()

    init() {
        CrashListener.shared.listen()
        RideRecorder.shared.appStarts()
        app = AppModel()
        live = LiveServices(app: app)
        lastWay = LastWayStore(app: app, search: search, live: live)
        now = NowHome(app: app, search: search)
        watch = WatchLink.isShipped ? WatchTeller(app: app, tracking: live.tracking, search: search) : nil
        live.tracking.tellOutside = { [watch] in
            OutsideJourneys.shared.follow($0, aboard: $1)
            watch?.follow($0)
        }
        AppRouter.shared.openFollowed = { [live] in live.openTracking() }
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
            Task { await start.ready().live.tracking.forget() } // (or the trip would be offered again)
            // (its alarms to get off may come before the unlock)
            let notices = SystemNotices()
            notices.remove(await notices.pendingIDs().filter { $0.hasPrefix(TripReminders.stopPrefix) })
            await TripActivity.endOrphans()
        }
        TripActivityActions.next = { await TripActivity.markOrphans() }
        TripActivityActions.findWay = { await start.ready().live.findAnotherWay() }
        Task {
            _ = await start.ready()
            // (they had no words and no places to show)
            WidgetCenter.shared.reloadAllTimelines()
            ControlCenter.shared.reloadAllControls()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent n: UNNotification) async -> UNNotificationPresentationOptions
    {
        [
            .banner,
            .sound,
            .list
        ]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive r: UNNotificationResponse
    ) async {
        nonisolated(unsafe) let content = r.notification.request.content
        let id = r.actionIdentifier
        await answer(content, id)
    }

    /// (iOS may put the app to sleep as soon as this is done)
    private func answer(_ content: UNNotificationContent, _ id: String) async {
        if let parts = start.value { return await parts.live.reminders.answer(content, id) }
        guard id == ReminderCenter.Action.snooze.rawValue else {
            Task { await start.ready().live.reminders.answer(content, id) }
            return
        }
        // ("5 more minutes" cannot wait for the unlock: the same reminder again, with all that it carries; under the name that no other trip's has)
        guard let again = content.mutableCopy() as? UNMutableNotificationContent else { return }
        let notices = SystemNotices(), pressed = ContinuousClock.now
        await notices.book(UNNotificationRequest(
            identifier: TripReminders.snoozedID,
            content: again,
            trigger: UNTimeIntervalNotificationTrigger(timeInterval: TripReminders.snoozeS, repeats: false)
        ))
        Task {
            let reminders = await start.ready().live.reminders,
                ago = (ContinuousClock.now - pressed) / Duration.seconds(1)
            guard ago < TripReminders.snoozeS - 1 else { return } // (it has come)
            // (from here on the app knows of it: it can be seen and taken back)
            notices.remove([TripReminders.snoozedID])
            await reminders.answer(content, id, ago: ago)
        }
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
        .onOpenURL { url in
            if url.isFileURL { AppRouter.shared.file = url }
            else if let link = AppLink(url) { AppRouter.shared.open(link) }
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) {
            if let link = $0.webpageURL.flatMap(AppLink.init) { AppRouter.shared.open(link) }
        }
        .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in
            Task { await start.ready().live.openTracking() }
        }
    }
}
