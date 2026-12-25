import Foundation

// What is read back of the reminders as the app starts (`ReminderCenter`).

nonisolated enum KeptReminder {
    /// Any moment from 2001 to 2100 is a time.
    static let times = 978_307_200...4_102_444_800.0
    /// One that is over leaves the device this much later (s): the phone's clock may be wrong at a start, and no answer has corrected it yet.
    static let spareS = 86_400.0
}

nonisolated extension TripReminders.Leave {
    /// Its times are some that can be said and waited for.
    var isSound: Bool { KeptReminder.times.contains(at) && KeptReminder.times.contains(ends) }
    /// It has come, and there is nothing to say or to move any more.
    func isOver(now: Double) -> Bool { max(at, ends) <= now }
}

nonisolated extension TripReminders.Stop {
    var isSound: Bool { KeptReminder.times.contains(at) && KeptReminder.times.contains(fire) }
}

nonisolated extension LastWayReminder {
    var isSound: Bool { [way.leave, way.ride, way.asked].allSatisfy(KeptReminder.times.contains) }
}
