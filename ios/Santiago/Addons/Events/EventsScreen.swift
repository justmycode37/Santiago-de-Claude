import CoreLocation
import SwiftUI

/// The community events as a list, the nearest or the soonest first: those of "Events for you" (the settings the map follows too), narrowed by
/// date and by a search. A tap opens the event's page. (The web has them on the map only.)
struct EventsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var store
    @Environment(EventsStore.self) private var events

    enum Order: String, CaseIterable { case nearest, soonest }

    @State private var query = ""
    @State private var date = EventDateFilter.any
    @State private var order = Order.nearest
    @State private var list: [Item] = []
    @State private var ready = false

    var body: some View {
        SetPage(Text("Events"), back: Text("Add-ons")) {
            SetFind("Search events", text: $query)
        } content: {
            SetGroup {
                SetChoice(WebIcon.EventPage.time.on(Palette.navy), Text("Date"), value: $date, choices: EventDateFilter.allCases.map { ($0, Text(LocalizedStringKey($0.label))) })
                SetChoice(WebIcon.K.list.on(Palette.navy), Text("Sort by"), value: $order, choices: [(.nearest, Text("Nearest first")), (.soonest, Text("Soonest first"))])
                    .setLine()
            }
            if !list.isEmpty {
                SetHead(Text("\(list.count) events"))
                LazyVStack(spacing: 0) { ForEach(list) { row($0, isFirst: $0.id == list.first?.id) } }
                    .padding(.vertical, 4)
                    .background(Palette.spCard, in: RoundedRectangle(cornerRadius: 20, style: .circular))
            } else if ready { SetFoot("No events match. Turn off a filter to see more.") }
        }
        .scrollDismissesKeyboard(.immediately)
        .task(id: Question(query: query, date: date, order: order, tags: store.settings.eventTags, newcomer: store.settings.newcomer, words: [AppText.language.code, AppText.bundle.bundlePath])) { await fill() }
    }

    private func row(_ item: Item, isFirst: Bool) -> some View {
        NavigationLink(value: SheetRoute.event(item.event.id)) {
            SetRow(item.event.cat.icon, Text(verbatim: item.event.title), note: when(item) + Text(verbatim: "\n") + Text(line: item.place)) { SetChevron() }
        }
        .buttonStyle(.setRow)
        .setLine(!isFirst)
    }

    private func when(_ item: Item) -> Text { item.more > 0 ? Text("\(Text(line: item.when)) · +\(item.more) dates") : Text(line: item.when) }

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

        nonisolated func worded() -> Item {
            var item = self
            item.when = event.whenLine
            let venue = event.areaOnly == true ? String(localized: "Town area") : event.venue.components(separatedBy: ", ").first ?? event.venue
            let distance = km < 0.995 ? JourneyTimeline.distance(km * 1000) : Measurement(value: km, unit: UnitLength.kilometers).formatted(
                .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(km < 10 ? 1 : 0)).locale(AppText.locale)))
            item.place = [distance, venue, venue.localizedStandardContains(event.city) ? nil : event.city].compactMap(\.self).joined(separator: " · ")
            return item
        }
    }

    /// What the list depends on.
    private struct Question: Equatable {
        var query: String
        var date: EventDateFilter
        var order: Order
        var tags: [String]
        var newcomer: Bool
        /// The app's language and where its words are from: the rows hold theirs. (A new language writes its dates at once, and
        /// its words come one after the other.)
        var words: [String]
    }

    private func fill() async {
        await events.load()
        let now = AppClock.now
        let shown = events.visible(for: store.settings, now: now)
        let (here, query, order, range) = (app.here, query, order, date.range(now: now))
        let result = await Task.detached(priority: .userInitiated) {
            Self.arrange(shown, query: query, range: range, order: order, here: here, now: now)
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(ready ? .snappy : nil) { list = result }
        ready = true
    }

    nonisolated static func arrange(_ events: [CommunityEvent], query: String, range: (from: Date, to: Date)?, order: Order,
                                    here: CLLocationCoordinate2D, now: Date) -> [Item] {
        let from = CLLocation(latitude: here.latitude, longitude: here.longitude)
        let words = query.split(separator: " ").map(String.init)
        var list = events.filter { e in
            if let range, !EventDates.isOn(e, from: range.from, to: range.to) { return false }
            return words.allSatisfy { w in [e.title, e.city, e.venue, e.about].contains { $0.localizedStandardContains(w) } }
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
        return (start == nil ? EventPhrases.rhythm(words, locale: AppText.locale) : words).replacing("–", with: "\u{2060}–\u{2060}")
    }
}

