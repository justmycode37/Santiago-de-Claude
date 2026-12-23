import UIKit
import UserNotifications

/// Tells the traveller what `TrackAlert` says: a buzz while the app is on screen, a local notification when it is not (a buzz does
/// nothing then, and the trip is followed in the background). Permission is asked when a trip is first followed.
enum TrackNotifier {
    static func requestPermission() {
        #if DEBUG
        // (nobody answers it when a scene is photographed, and it would lie over every picture after that)
        if ProcessInfo.processInfo.environment["SANTIAGO_SCENE"] != nil { return }
        #endif
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func deliver(_ alert: TrackAlert) {
        if UIApplication.shared.applicationState == .active {
            UINotificationFeedbackGenerator().notificationOccurred(alert.kind == .success ? .success : .warning)
            return
        }
        let content = UNMutableNotificationContent()
        content.title = alert.title
        content.body = alert.body
        content.sound = .default
        // (shown through a focus or a silenced phone where the app has the Time Sensitive Notifications capability; else as any other)
        content.interruptionLevel = .timeSensitive
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "santiago.track.\(alert.key)", content: content, trigger: nil))
    }

    /// The trip is over: what was said stays no longer on the lock screen.
    static func clear() {
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }
}
