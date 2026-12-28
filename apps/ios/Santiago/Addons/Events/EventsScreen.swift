import CoreLocation
import SwiftUI

/// The community events as a list, the nearest or the soonest first: those of "Events for you" (the settings the map follows
/// too), narrowed by date and by a search. A tap opens the event's page. With a topic, only the events on that subject, on
/// the map as well ("Language courses" in the search).
struct EventsScreen: View {
    var topic: EventTopic?
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var store
    @Environment(EventsStore.self) private var events
    @Environment(Addons.self) private var addons
    @Environment(\.dynamicTypeSize) private var typeSize

    enum Order: String, CaseIterable { case nearest, soonest }

    @State private var query = ""
    @State private var date = EventDateFilter.any
    @State private var order = Order.nearest
    @State private var list: [Item] = []
    @State private var ready = false

    var body: some View {
        List {
            Section {
                filters
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }
            if !addons.isEnabled(.events) {
                Section {
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(
                        alignment: .leading,
                        spacing: 8
                    )) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Text("Community events is off").foregroundStyle(.secondary).frame(
                            maxWidth: .infinity,
                            alignment: .leading
                        )
                        Button { Haptics.play(.success); withAnimation(.snappy) { addons.install(.events) } } label: {
                            Text("Turn on").foregroundStyle(Palette.accentInk).frame(minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.words)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if !list.isEmpty {
                Section {
                    ForEach(list) { item in
                        NavigationLink(value: SheetRoute.event(item.event.id)) { EventRow(item: item).padding(
                            .vertical,
                            4
                        ) }
                        .listRowSeparatorTint(Palette.line)
                    }
                } header: { Text("\(list.count) events") }
                    .listRowBackground(Color.clear)
                    .listSectionSeparator(.hidden, edges: .top)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .softEdges()
        .overlay {
            if ready, list.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView(
                        "No events",
                        systemImage: "calendar",
                        description: Text("No events match. Turn off a filter to see more.")
                    )
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .navigationTitle(topic == .language ? Text("Language courses") : Text("Events"))
        // (small: under a page without a bar a large one lies over the search field, now and then)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("Sort by", selection: $order) {
                        Text("Nearest first").tag(Order.nearest)
                        Text("Soonest first").tag(Order.soonest)
                    }
                } label: { Image(systemName: "arrow.up.arrow.down") }
                    .tint(.primary)
                    .accessibilityLabel("Sort by")
                    .haptic(.select, trigger: order)
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search events"))
        .task(id: Question(
            query: query,
            date: date,
            order: order,
            tags: store.settings.eventTags,
            newcomer: store.settings.newcomer,
            words: [AppText.language.code, AppText.bundle.bundlePath]
        )) { await fill() }
    }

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
        let shown = topic.map { events.about($0, now: now) } ?? events.visible(for: store.settings, now: now)
        let (here, query, order, range) = (app.here, query, order, date.range(now: now))
        let first = !ready
        let result = await Task.detached(priority: .userInitiated) {
            Self.arrange(shown, query: query, range: range, order: order, here: here, now: now)
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(first ? nil : .snappy) { list = result }
        ready = true
        // the search's language courses: the map goes to the nearest where it shows none
        if first, topic != nil, let near = result.min(by: { $0.km < $1.km }), near.km > 2 { app.map.show(
            near.event.place.coordinate,
            zoom: 14
        ) }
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

    private var filters: some View {
        @Bindable var store = store
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Date", selection: $date) {
                        ForEach(EventDateFilter.allCases) { Text(LocalizedStringKey($0.label)).tag($0) }
                    }
                } label: { Text(LocalizedStringKey(date.label)) }
                    .buttonStyle(ChipLook(on: date != .any))
                if topic == nil {
                    chip("New to Switzerland", $store.settings.newcomer)
                    chip("Blind or low vision", $store.settings.lowVision)
                    chip("Free food", $store.settings.freeFood)
                    chip("Women’s groups", $store.settings.women)
                    chip("Adaptive sport", $store.settings.adaptiveSport)
                }
            }
            .padding(.vertical, 4)
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .knowsItsDrag()
        .haptic(.select, trigger: store.settings.eventTags)
        .haptic(.select, trigger: date)
    }

    private func chip(_ title: LocalizedStringKey, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: { Text(title) }
            .buttonStyle(.chip(on: on.wrappedValue))
            .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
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

/// An event in a list: its category's symbol, name, when (and how many dates follow), where, and a picture at its end if it has one.
struct EventRow: View {
    /// With its lines (`worded`).
    let item: EventsScreen.Item
    @Environment(\.dynamicTypeSize) private var typeSize

    private var event: CommunityEvent { item.event }

    var body: some View {
        HStack(spacing: 12) {
            SearchIconView(icon: SearchIcon(symbol: event.cat.symbol))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: event.title).font(.body.weight(.semibold))
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                when.font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                PartsText(item.place).font(.footnote).foregroundStyle(.secondary)
                    .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
            if event.imageURL != nil, !typeSize.isAccessibilitySize {
                Spacer(minLength: 0)
                EventPicture(event: event, points: 100).frame(width: 60, height: 60).clipShape(RoundedRectangle(
                    cornerRadius: 12,
                    style: .continuous
                ))
                .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(
                    Palette.line,
                    lineWidth: 0.5
                ) } // (a logo on white)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var when: PartsText {
        PartsText(
            item.when,
            last: item
                .more > 0 ? Text(verbatim: String(localized: "+\(item.more) dates").replacing(" ", with: "\u{A0}"))
                .foregroundStyle(.secondary) : nil
        )
    }
}
