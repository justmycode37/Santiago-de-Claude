import SwiftUI
import UserNotifications
import WidgetKit

/// What the app is made of: it reads what is kept on the device, so it is made only once that can be read (`WhenUnlocked`).
final class AppParts {
    let app: AppModel
    /// (made here and not by a view: iOS may start the app in the background, for a button of the Live Activity)
    let live: LiveServices
    let search: SearchStore
    let lastWay: LastWayStore

    init() {
        let search = SearchStore()
        app = AppModel()
        live = LiveServices(app: app)
        lastWay = LastWayStore(app: app, search: search, live: live)
        self.search = search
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
        await notices.book(UNNotificationRequest(identifier: TripReminders.snoozedID, content: again, trigger: UNTimeIntervalNotificationTrigger(timeInterval: TripReminders.snoozeS, repeats: false)))
        Task {
            let reminders = await start.ready().live.reminders, ago = (ContinuousClock.now - pressed) / Duration.seconds(1)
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
        ZStack { if start.isStuck { StartFailureScreen() } else { Color(.systemBackground).ignoresSafeArea() } }
        .onChange(of: phase, initial: true) { _, _ in start.look() }
        // (what they tapped to come here is not lost)
        .onOpenURL { url in
            if url.isFileURL { AppRouter.shared.file = url } else if let link = AppLink(url) { AppRouter.shared.open(link) }
        }
        .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { if let link = $0.webpageURL.flatMap(AppLink.init) { AppRouter.shared.open(link) } }
        .onContinueUserActivity(NSUserActivityTypeLiveActivity) { _ in Task { await start.ready().live.openTracking() } }
    }
}

/// What it says when what is kept cannot be read (`.start-failure` in index.html).
struct StartFailureScreen: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Something went wrong").type(20, 700, line: 25).foregroundStyle(Palette.barText).accessibilityAddTraits(.isHeader)
            Text("Santiago cannot read your data yet. Close the app and open it again.").type(16, line: 23.2).foregroundStyle(Palette.barSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .padding(.top, 4)
        .overlay(alignment: .top) { Palette.tang.frame(height: 4) }
        .background(Palette.sheetBg)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .circular))
        .surface(Palette.sheetBg, in: RoundedRectangle(cornerRadius: 12, style: .circular))
        .frame(maxWidth: 420)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.pageBg.ignoresSafeArea())
    }
}
