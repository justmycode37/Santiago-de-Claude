import Foundation

/// When the sun rises and sets, to a few minutes (the usual approximation, after the U.S. weather service's). Mountains are not in it.
nonisolated struct Daylight: Hashable, Sendable {
    var rise: Date
    var set: Date

    /// The day that `date` is in, by the Swiss clock; nil where the sun does not rise or set that day.
    init?(on date: Date, at p: SportPoint) {
        guard let noon = SwissTime.calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) else { return nil }
        let rad = Double.pi / 180
        // days since noon on 1 January 2000 at Greenwich, and the sun's place on its yearly way
        let n = ((noon.timeIntervalSince1970 - 946_728_000) / 86400).rounded()
        let mean = n - p.lon / 360
        let anomaly = (357.5291 + 0.98560028 * mean).truncatingRemainder(dividingBy: 360) * rad
        let centre = 1.9148 * sin(anomaly) + 0.02 * sin(2 * anomaly) + 0.0003 * sin(3 * anomaly)
        let long = ((anomaly / rad + centre + 282.9372).truncatingRemainder(dividingBy: 360)) * rad
        let transit = mean + 0.0053 * sin(anomaly) - 0.0069 * sin(2 * long)
        let tilt = asin(sin(long) * sin(23.4397 * rad))
        // (the sun's upper edge, and what the air bends)
        let hour = (sin(-0.833 * rad) - sin(p.lat * rad) * sin(tilt)) / (cos(p.lat * rad) * cos(tilt))
        guard abs(hour) <= 1 else { return nil }
        let half = acos(hour) / (2 * .pi)
        func moment(_ day: Double) -> Date {
            Date(timeIntervalSince1970: 946_728_000 + day * 86400)
        }
        (rise, set) = (moment(transit - half), moment(transit + half))
    }
}
