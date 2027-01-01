import CoreLocation
import Foundation

/// The rows of the events' list: which of them, in which order, and what each says.
nonisolated enum EventList {
    enum Order: String, CaseIterable, Sendable { case nearest, soonest }

    struct Item: Identifiable, Sendable {
        var event: CommunityEvent
        var km: Double
        /// The later dates of the same event.
        var more = 0
        /// When it is next, for the order: those that go on come after the dated ones.
        var day: Date
        /// The row's lines in the app's language (`worded`): once for the list, not each time a row is drawn.
        private(set) var when = "", place = ""
        var id: String { event.id }

        nonisolated init(_ event: CommunityEvent, km: Double = 0, now: Date) {
            (self.event, self.km) = (event, km)
            day = event.firstDay.map { max($0, now) } ?? .distantFuture
        }

        nonisolated func worded(withDistance: Bool = true) -> Item {
            var item = self
            item.when = event.whenLine
            let venue = event.areaOnly == true ? String(localized: "Town area") : event.venue
                .components(separatedBy: ", ").first ?? event.venue
            let distance: String? = !withDistance ? nil : km < 0.995 ? JourneyTimeline
                .distance(km * 1000) : Measurement(
                    value: km,
                    unit: UnitLength.kilometers
                ).formatted(
                    .measurement(
                        width: .abbreviated,
                        usage: .asProvided,
                        numberFormatStyle: .number.precision(.fractionLength(km < 10 ? 1 : 0)).locale(AppText.locale)
                    )
                )
            item.place = [distance, venue, venue.localizedStandardContains(event.city) ? nil : event.city]
                .compactMap(\.self).joined(separator: " · ")
            return item
        }
    }

    nonisolated static func arrange(
        _ events: [CommunityEvent],
        query: String,
        range: (from: Date, to: Date)?,
        order: Order,
        here: CLLocationCoordinate2D,
        now: Date
    ) -> [Item] {
        let from = CLLocation(latitude: here.latitude, longitude: here.longitude)
        let words = query.split(separator: " ").map(String.init)
        var list = events.filter { e in
            if let range, !EventDates.isOn(e, from: range.from, to: range.to) { return false }
            return words
                .allSatisfy { w in [e.title, e.city, e.venue, e.about].contains { $0.localizedStandardContains(w) } }
        }.map { Item($0, km: from.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon)) / 1000, now: now) }
        switch order {
        case .nearest: list.sort { ($0.km, $0.day) < ($1.km, $1.day) }
        case .soonest: list.sort { ($0.day, $0.km) < ($1.day, $1.km) }
        }
        return folded(list).map { $0.worded() }
    }

    /// A series (the same name at the same pin) is one row, at the first of its dates in the list.
    nonisolated static func folded(_ list: [Item]) -> [Item] {
        var rows: [Item] = [], place: [String: Int] = [:]
        for item in list {
            guard item.event.isOneDate else { rows.append(item); continue }
            let series = "\(item.event.title)|\(item.event.pinKey)"
            if let i = place[series] { rows[i].more += 1; continue }
            place[series] = rows.count
            rows.append(item)
        }
        return rows
    }
}

nonisolated extension CommunityEvent {
    /// When it is, in the app's language; word joiners keep a line from breaking inside "11:30–12:30".
    var whenLine: String {
        let words = EventDates.text(when, locale: AppText.locale)
        return (start == nil ? EventPhrases.rhythm(words, locale: AppText.locale) : words).replacing(
            "–",
            with: "\u{2060}–\u{2060}"
        )
    }
}
