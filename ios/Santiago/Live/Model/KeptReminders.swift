import Foundation

// What is read back of the reminders as the app starts (`ReminderCenter`).

nonisolated enum KeptReminder {
    /// Any moment from 2001 to 2100 is a time.
    static let times = 978_307_200...4_102_444_800.0
}

nonisolated extension TripReminders.Leave {
    /// Its times are some that can be said and waited for.
    var isSound: Bool { KeptReminder.times.contains(at) && KeptReminder.times.contains(ends) }
}

nonisolated extension TripReminders.Stop {
    var isSound: Bool { KeptReminder.times.contains(at) && KeptReminder.times.contains(fire) }
}

nonisolated extension LastWayReminder {
    var isSound: Bool { [way.leave, way.ride, way.asked].allSatisfy(KeptReminder.times.contains) }
}
