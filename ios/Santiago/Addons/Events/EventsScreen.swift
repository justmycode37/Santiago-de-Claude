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
                    Text("Community events is off. Switch it on in Add-ons to see events on the map.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    Button { app.openSettings(at: .addon(.events)) } label: { Text("Add-ons").foregroundStyle(Palette.accentInk) }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            if !list.isEmpty {
                Section {
                    ForEach(list) { item in
                        NavigationLink(value: SheetRoute.event(item.event.id)) { EventRow(event: item.event, km: item.km).padding(.vertical, 4) }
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
        var id: String { event.id }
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
        let first = !ready
        let result = await Task.detached(priority: .userInitiated) {
            Self.arrange(shown, query: query, range: range, order: order, here: here, now: now)
        }.value
        guard !Task.isCancelled else { return }
        withAnimation(first ? nil : .snappy) { list = result }
        ready = true
        // the search's language courses: the map goes to the nearest where it shows none
        if first, topic != nil, let near = result.min(by: { $0.km < $1.km }), near.km > 2 { app.map.show(near.event.place.coordinate, zoom: 14) }
    }

    nonisolated static func arrange(_ events: [CommunityEvent], query: String, range: (from: Date, to: Date)?, order: Order,
                                    here: CLLocationCoordinate2D, now: Date) -> [Item] {
        let from = CLLocation(latitude: here.latitude, longitude: here.longitude)
        let words = query.split(separator: " ").map(String.init)
        var list = events.filter { e in
            if let range, !EventDates.isOn(e, from: range.from, to: range.to) { return false }
            return words.allSatisfy { w in [e.title, e.city, e.venue, e.about].contains { $0.localizedStandardContains(w) } }
        }.map { Item(event: $0, km: from.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon)) / 1000) }
        switch order {
        case .nearest: list.sort { $0.km < $1.km }
        case .soonest: // the dated ones by day, then those that go on
            list.sort { a, b in
                let (x, y) = (a.event.start.map { max($0, now) } ?? .distantFuture, b.event.start.map { max($0, now) } ?? .distantFuture)
                return x == y ? a.km < b.km : x < y
            }
        }
        return list
    }

    private var filters: some View {
        @Bindable var store = store
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Date", selection: $date) {
                        ForEach(EventDateFilter.allCases) { Text(LocalizedStringKey($0.label)).tag($0) }
                    }
                } label: { Label(LocalizedStringKey(date.label), systemImage: "calendar") }
                    .buttonStyle(.chip(on: date != .any))
                if topic == nil {
                    chip("New to Switzerland", "suitcase", $store.settings.newcomer)
                    chip("Blind or low vision", "eye", $store.settings.lowVision)
                    chip("Free food", "fork.knife", $store.settings.freeFood)
                    chip("Women’s groups", "person", $store.settings.women)
                    chip("Adaptive sport", "figure.roll", $store.settings.adaptiveSport)
                }
            }
            .padding(.vertical, 4)
        }
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .sensoryFeedback(.selection, trigger: store.settings.eventTags)
    }

    private func chip(_ title: LocalizedStringKey, _ symbol: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: { Label(title, systemImage: symbol) }
            .buttonStyle(.chip(on: on.wrappedValue))
            .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }
}

extension CommunityEvent {
    /// When it is, in the app's language; word joiners keep a line from breaking inside "11:30–12:30".
    var whenLine: String { EventDates.text(when, locale: AppText.locale).replacing("–", with: "\u{2060}–\u{2060}") }
}

/// An event in a list: its picture, name, when, and where.
struct EventRow: View {
    let event: CommunityEvent
    var km: Double?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        HStack(spacing: 12) {
            if !typeSize.isAccessibilitySize {
                EventPicture(event: event).frame(width: 60, height: 60).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.line, lineWidth: 0.5) } // (a logo on white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: event.title).font(.body.weight(.semibold)).lineLimit(2)
                Text(verbatim: event.whenLine).font(.subheadline).lineLimit(typeSize.isAccessibilitySize ? 3 : 2)
                Text(verbatim: place).font(.footnote).foregroundStyle(.secondary).lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    private var place: String {
        let venue = event.areaOnly == true ? String(localized: "Town area") : event.venue.components(separatedBy: ", ").first ?? event.venue
        let distance = km.map { Measurement(value: $0, unit: UnitLength.kilometers).formatted(
            .measurement(width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength($0 < 10 ? 1 : 0)).locale(AppText.locale))) }
        return [distance, venue, venue.localizedStandardContains(event.city) ? nil : event.city].compactMap(\.self).joined(separator: " · ")
    }
}
