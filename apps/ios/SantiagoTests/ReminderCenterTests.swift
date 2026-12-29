import Foundation
import Testing
import UserNotifications
@testable import Santiago

/// What `ReminderCenter` keeps on the device: all of it, and each only when it has changed.
@MainActor struct ReminderCenterTests {
    private final class Silent: NoticeCenter {
        func attach(_: UNUserNotificationCenterDelegate, categories _: Set<UNNotificationCategory>) {}
        func name(_: Set<UNNotificationCategory>) {}
        func isDenied() async -> Bool {
            false
        }
        func authorize() async -> Bool {
            true
        }
        func add(_: UNNotificationRequest) {}
        func book(_: UNNotificationRequest) async {}
        func remove(_: [String]) {}
        func pendingIDs() async -> [String] {
            []
        }
    }
    /// Notes which keys are written.
    private final class Noted: UserDefaults {
        var written: [String] = []
        override func set(_ value: Any?, forKey key: String) {
            written.append(key)
            super.set(value, forKey: key)
        }
    }

    @Test func onlyWhatHasChangedIsWritten() throws {
        let suite = "reminders-\(UUID().uuidString)", d = try #require(Noted(suiteName: suite))
        defer { d.removePersistentDomain(forName: suite) }
        func center(at t: Double) -> ReminderCenter {
            ReminderCenter(center: Silent(), defaults: d, now: { t })
        }
        let leave = TripReminders.Leave(trip: "Zug|1@2@3|Bern", at: 5000, body: "Now")
        func off(at t: Double) -> GetOffNow {
            var o = GetOffNow()
            _ = o.sync([.init(key: "a", stop: "Zug", line: "S1", arrives: t, isAhead: true, wasOn: true, isThere: false,
                              isFar: false)], now: 1000)
            return o
        }
        let c = center(at: 1000)
        c.rules = TripReminders(leave: leave, stops: ["a": .init(at: 3000, fire: 2900)], offs: off(at: 3000))
        #expect(Set(d.written) == ["santiago.leave", "santiago.snoozed", "santiago.stops", "santiago.offs"])
        d.written = []
        c.rules = c.rules
        #expect(d.written.isEmpty)
        // the train is a little later, again and again
        for t in [3010.0, 3020, 3030] {
            c.rules = TripReminders(leave: leave, stops: c.rules.stops, offs: off(at: t))
        }
        #expect(d.written == ["santiago.offs", "santiago.offs", "santiago.offs"])
        // after the app was ended all of it is there
        let again = center(at: 1000)
        #expect(again.rules == c.rules)
        // what is over by then goes with the first change, whichever that is
        let late = center(at: 9000)
        #expect(late.rules.leave == nil && d.data(forKey: "santiago.leave") != nil)
        late.rules = TripReminders()
        #expect(["santiago.leave", "santiago.stops", "santiago.offs"].allSatisfy { d.data(forKey: $0) == nil })
    }
}
