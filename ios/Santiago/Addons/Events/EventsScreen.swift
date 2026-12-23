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
                    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(spacing: 12))
                    layout {
                        Text("Community events is off").foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                        Button { withAnimation(.snappy) { addons.install(.events) } } label: {
                            Text("Turn on").foregroundStyle(Palette.accentInk).frame(minHeight: 44).contentShape(Rectangle())
                        }
                            .buttonStyle(PressFade())
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if !list.isEmpty {
                Section {
                    ForEach(list) { item in
                        NavigationLink(value: SheetRoute.event(item.event.id)) {
                            EventRow(event: item.event, km: item.km, more: item.more, precomputedWhen: item.whenText, precomputedPlace: item.placeText)
                                .equatable()
                                .padding(.vertical, 4)
                        }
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
                    ContentUnavailableView("No events", systemImage: "calendar", description: Text("No events match. Turn off a filter to see more."))
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .navigationTitle(topic == .language ? Text("Language courses") : Text("Events"))
        .navigationBarTitleDisplayMode(.large)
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
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: Text("Search events"))
        .task(id: Question(query: query, date: date, order: order, tags: store.settings.eventTags, newcomer: store.settings.newcomer)) { await fill() }
    }

    struct Item: Identifiable, Sendable {
        var event: CommunityEvent
        var km: Double
        /// The later dates of the same event.
        var more = 0
        /// When it is next, for the order: those that go on come after the dated ones.
        var day: Date
        /// Pre-formatted lines computed off-main-actor so scrolling rows do zero DateFormatter/Measurement work.
        var whenText: String?
        var placeText: String?
        var id: String { event.id }

        nonisolated init(_ event: CommunityEvent, km: Double = 0, now: Date) {
            (self.event, self.km) = (event, km)
            day = event.firstDay.map { max($0, now) } ?? .distantFuture
        }
    }

    /// What the list depends on.
    private struct Question: Equatable {
        var query: String
        var date: EventDateFilter
        var order: Order
        var tags: [String]
        var newcomer: Bool
    }

    private func fill() async {
        await events.load()
        let now = AppClock.now
        let shown = topic.map { events.about($0, now: now) } ?? events.visible(for: store.settings, now: now)
        let (here, query, order, range) = (app.here, query, order, date.range(now: now))
        let locale = AppText.locale, townArea = String(localized: "Town area"), preformat = !PerfFlags.useOld
        let first = !ready
        let result = await Task.detached(priority: .userInitiated) {
            var arranged = Self.arrange(shown, query: query, range: range, order: order, here: here, now: now)
            if preformat {
                for i in arranged.indices {
                    let e = arranged[i].event
                    let words = EventDates.text(e.when, locale: locale, now: now)
                    arranged[i].whenText = (e.start == nil ? EventPhrases.rhythm(words, locale: locale) : words).replacing("–", with: "\u{2060}–\u{2060}")
                    arranged[i].placeText = EventRow.formatPlace(event: e, km: arranged[i].km, locale: locale, townArea: townArea)
                }
            }
            return arranged
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(first ? nil : .snappy) { list = result }
        ready = true
        // the search's language courses: the map goes to the nearest where it shows none
        if first, topic != nil, let near = result.min(by: { $0.km < $1.km }), near.km > 2 { app.map.show(near.event.place.coordinate, zoom: 14) }
    }

    nonisolated static func arrange(_ events: [CommunityEvent], query: String, range: (from: Date, to: Date)?, order: Order,
                                    here: CLLocationCoordinate2D, now: Date) -> [Item] {
        let words = query.split(separator: " ").map(String.init)
        var list: [Item] = []
        list.reserveCapacity(events.count)
        for e in events {
            if let range, !EventDates.isOn(e, from: range.from, to: range.to) { continue }
            if !words.isEmpty {
                let ok = words.allSatisfy { w in
                    e.title.localizedStandardContains(w) || e.city.localizedStandardContains(w) ||
                    e.venue.localizedStandardContains(w) || e.about.localizedStandardContains(w)
                }
                if !ok { continue }
            }
            let km = OutsideModel.distanceM(here, CLLocationCoordinate2D(latitude: e.lat, longitude: e.lon)) / 1000
            list.append(Item(e, km: km, now: now))
        }
        switch order {
        case .nearest: list.sort { ($0.km, $0.day) < ($1.km, $1.day) }
        case .soonest: list.sort { ($0.day, $0.km) < ($1.day, $1.km) }
        }
        return folded(list)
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
                    .buttonStyle(.chip(on: date != .any))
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
        .sensoryFeedback(.selection, trigger: store.settings.eventTags)
    }

    private func chip(_ title: LocalizedStringKey, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: { Text(title) }
            .buttonStyle(.chip(on: on.wrappedValue))
            .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }
}

extension CommunityEvent {
    /// When it is, in the app's language; word joiners keep a line from breaking inside "11:30–12:30".
    var whenLine: String {
        let words = EventDates.text(when, locale: AppText.locale)
        return (start == nil ? EventPhrases.rhythm(words, locale: AppText.locale) : words).replacing("–", with: "\u{2060}–\u{2060}")
    }
}

/// An event in a list: its picture, name, when (and how many dates follow), and where.
struct EventRow: View, Equatable {
    let event: CommunityEvent
    var km: Double?
    var more = 0
    var precomputedWhen: String?
    var precomputedPlace: String?
    @Environment(\.dynamicTypeSize) private var typeSize

    static func == (a: EventRow, b: EventRow) -> Bool {
        a.event.id == b.event.id && a.more == b.more && a.precomputedWhen == b.precomputedWhen &&
        a.precomputedPlace == b.precomputedPlace && (a.km.map { Int($0 * 100) } == b.km.map { Int($0 * 100) })
    }

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                EventPicture(event: event).frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.5) } // (a logo on white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: event.title).font(.body.weight(.semibold)).lineLimit(2)
                when.font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                Text(verbatim: precomputedPlace ?? place).font(.footnote).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var when: Text {
        let next = Text(verbatim: precomputedWhen ?? event.whenLine)
        return more > 0 ? Text("\(next) · \(Text("+\(more) dates").foregroundStyle(.secondary))") : next
    }

    private var place: String {
        Self.formatPlace(event: event, km: km, locale: AppText.locale, townArea: String(localized: "Town area"))
    }

    nonisolated static func formatPlace(event: CommunityEvent, km: Double?, locale: Locale, townArea: String) -> String {
        let venue: String
        if event.areaOnly == true {
            venue = townArea
        } else if let comma = event.venue.range(of: ", ") {
            venue = String(event.venue[..<comma.lowerBound])
        } else {
            venue = event.venue
        }
        let distance = km.map { km -> String in
            if km < 0.995 { return JourneyTimeline.distance(km * 1000) }
            if !PerfFlags.useOld {
                if km < 10 {
                    let tenths = Int((km * 10).rounded())
                    let sep = locale.decimalSeparator ?? "."
                    return "\(tenths / 10)\(sep)\(tenths % 10) km"
                }
                return "\(Int(km.rounded())) km"
            }
            return Measurement(value: km, unit: UnitLength.kilometers).formatted(
                .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(km < 10 ? 1 : 0)).locale(locale)))
        }
        let city = venue.localizedStandardContains(event.city) ? nil : event.city
        return [distance, venue, city].compactMap(\.self).joined(separator: " · ")
    }
}
