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

    private typealias Item = EventList.Item
    private typealias Order = EventList.Order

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
            EventList.arrange(shown, query: query, range: range, order: order, here: here, now: now)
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

/// An event in a list: its category's symbol, name, when (and how many dates follow), where, and a picture at its end if it has one.
struct EventRow: View {
    /// With its lines (`worded`).
    let item: EventList.Item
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
