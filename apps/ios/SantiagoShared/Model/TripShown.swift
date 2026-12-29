import Foundation

/// The next journey as it is drawn at one moment: the one that is followed, else the next of those saved (`OutsideJourney`).
nonisolated struct TripShown: Hashable, Sendable {
    /// nil: there is none.
    var now: TripNow?
    var words: OutsideWords
    var link: OutsideLink?
    /// The stop it is about.
    var stop = OutsideJourney.Stop(name: "")
    /// Its times are too old to go by.
    var isOld = false
    var isRightToLeft = false
    /// What stands under the time in the Lock Screen's circle, whether that is a stop's name, and the line beside the date.
    var circle = ""
    var isStopInCircle = false
    var line = ""
    /// Where there is none: what to do about it.
    var says: String

    /// - Parameters:
    ///   - now: the timetable's time
    ///   - isLast: the last picture there is, which may stay: no journey (`OutsideJourney.dates`)
    init(_ all: [OutsideJourney], words: OutsideWords, isRightToLeft: Bool = false, now: Double, isLast: Bool = false) {
        let next = OutsideJourney.next(of: all, now: now), j = isLast ? nil : next
        (self.words, self.isRightToLeft, link) = (words, isRightToLeft, j.map { .journey($0.id) })
        says = isLast && next != nil ? words.ranOut : words.noJourney
        self.now = j?.said(words, isRightToLeft: isRightToLeft, now: now)
        isOld = j?.isOld(now) ?? false
        if let j { stop = j.stop(now: now) }
        guard let n = self.now else { return }
        (circle, isStopInCircle, line) = Self.small(n, stop, now: now)
        let day = n.day.flatMap { $0.isEmpty ? nil : $0 }
        if n.tone == .trouble { line = parts([day, n.title]) } else if isOld {
            line = parts([[day, n.untilText].compactMap(\.self).joined(separator: " "), n.asOfText])
        }
    }
    private func parts(_ all: [String?]) -> String {
        LineOrder.line(
            all.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "),
            isRightToLeft: isRightToLeft
        )
    }

    /// For the circle, where its times are old: "As of 09:41", and the time alone (empty where they were never heard).
    var age: (text: String, time: String)? {
        guard isOld, let n = now, let text = n.asOfText else { return nil }
        return (text, n.asOf.map { OutsideClock.hm($0) } ?? "")
    }

    /// What VoiceOver says: what the widget shows.
    /// - Parameter isLocked: the names are hidden
    func spoken(isLocked: Bool = false) -> String {
        now?.spoken(words, isOld: isOld, isLocked: isLocked) ?? says
    }

    /// The Lock Screen's smallest. In the circle, under the time: the stop where it is the time of getting off (the line is the next ride's then), the day
    /// where it is another one, else the line. A clock that runs down needs no day. Beside the date: "Tomorrow 07:42 Stettbach"; what does not work,
    /// "Tomorrow · IC 8 is cancelled", and what is old, "07:42 · As of 07:01", are put together above.
    private static func small(_ n: TripNow, _ stop: OutsideJourney.Stop, now: Double) -> (String, Bool, String) {
        let day = n.day.flatMap { $0.isEmpty ? nil : $0 }
        let line = [day, n.untilText, n.place].compactMap(\.self).joined(separator: " ")
        guard n.isThen != true, let badge = n.badge else { return (stop.short, true, line) }
        if let day, case .time = n.left(now: Date(timeIntervalSince1970: now)) { return (day, false, line) }
        return (badge.label, false, line)
    }
}

nonisolated extension TripNow {
    /// "Platform 7" is said, the sign alone would be any number.
    func spoken(_ w: OutsideWords, isOld: Bool, isLocked: Bool) -> String {
        let age = isOld ? asOfText : nil
        if tone == .trouble {
            return isLocked ? w.journeyOff ?? "" : [title, detail, age].compactMap(\.self).joined(separator: ", ")
        }
        let when = clock == .leave ? "\(day ?? "") \(w.leaveAt) \(untilText ?? "")" : [day, untilLabel, untilLate]
            .compactMap(\.self).joined(separator: " ")
        let with = [isThen == true ? w.then : nil, badge.map { "\($0.word) \($0.label)" }]
            .compactMap(\.self).joined(separator: " ")
        let all: [String?] = [
            isLocked ? nil : title,
            when.trimmingCharacters(in: .whitespaces),
            with,
            isLocked ? nil : warning ?? detail,
            isLocked ? nil : "\(w.arrival) \(arrival)",
            age
        ]
        return all.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: ", ")
    }
}
