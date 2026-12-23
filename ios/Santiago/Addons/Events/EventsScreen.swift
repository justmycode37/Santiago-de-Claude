import CoreLocation
import SwiftUI

/// The community events as a list: the nearest first, filtered by the interests of "Events for you" (the settings the map
/// follows too), by date and by a search word. A tap opens the event's page.
struct EventsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var store
    @Environment(EventsStore.self) private var events
    @Environment(Addons.self) private var addons

    @State private var query = ""
    @State private var date = EventDateFilter.any

    var body: some View {
        List {
            Section {
                filters
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }
            if !addons.isEnabled(.events) {
                Section {
                    Label("Community events is off. Switch it on in Add-ons to see events on the map.", systemImage: "puzzlepiece.extension")
                        .font(.footnote)
                    NavigationLink("Add-ons", value: SheetRoute.addons)
                }
            }
            let list = shown
            Section {
                ForEach(list) { item in
                    NavigationLink(value: SheetRoute.event(item.event.id)) { EventRow(event: item.event, distance: item.km) }
                }
            } header: {
                Text("\(list.count) events")
            } footer: {
                if list.isEmpty { Text("No events match. Turn off a filter to see more.") }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(Text("Events"))
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: Text("Search events"))
        .onAppear { events.loadIfNeeded() }
    }

    private struct Item: Identifiable { var event: CommunityEvent; var km: Double; var id: String { event.id } }

    private var shown: [Item] {
        let s = store.settings
        let here = CLLocation(latitude: app.here.latitude, longitude: app.here.longitude)
        var list = events.visible(for: s)
        if let range = date.range() { list = list.filter { EventDates.isOn($0, from: range.from, to: range.to) } }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            list = list.filter { [$0.title, $0.city, $0.venue, $0.about].contains { $0.lowercased().contains(q) } }
        }
        return list
            .map { Item(event: $0, km: here.distance(from: CLLocation(latitude: $0.lat, longitude: $0.lon)) / 1000) }
            .sorted { $0.km < $1.km }
    }

    private var filters: some View {
        @Bindable var store = store
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Menu {
                    Picker("Date", selection: $date) {
                        ForEach(EventDateFilter.allCases) { Text(LocalizedStringKey($0.label)).tag($0) }
                    }
                } label: {
                    FilterChip(title: LocalizedStringKey(date.label), symbol: "calendar", isOn: date != .any)
                }
                chip("New to Switzerland", "globe.europe.africa.fill", $store.settings.newcomer)
                chip("Blind or low vision", "eye.fill", $store.settings.lowVision)
                chip("Free food", "fork.knife", $store.settings.freeFood)
                chip("Women’s groups", "person.fill", $store.settings.women)
                chip("Adaptive sport", "figure.roll", $store.settings.adaptiveSport)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 4)
        }
    }

    private func chip(_ title: LocalizedStringKey, _ symbol: String, _ on: Binding<Bool>) -> some View {
        Button { on.wrappedValue.toggle() } label: { FilterChip(title: title, symbol: symbol, isOn: on.wrappedValue) }
            .buttonStyle(.plain)
            .accessibilityAddTraits(on.wrappedValue ? .isSelected : [])
    }
}

/// A rounded filter button: navy when on, a neutral fill when off.
struct FilterChip: View {
    let title: LocalizedStringKey
    let symbol: String
    let isOn: Bool

    var body: some View {
        Label(title, systemImage: symbol)
            .font(.subheadline.weight(.medium))
            .padding(.horizontal, 12).padding(.vertical, 7)
            .foregroundStyle(isOn ? Color.white : Palette.accentInk)
            .background(isOn ? Palette.accent : Color(.secondarySystemFill), in: Capsule())
    }
}

struct EventRow: View {
    let event: CommunityEvent
    var distance: Double?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: event.cat.symbol)
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(event.cat.color.ink)
                .frame(width: 36, height: 36)
                .background(event.cat.color.fill, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(event.title).font(.headline).lineLimit(2)
                Text(event.shortWhen()).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Text(event.areaOnly == true ? event.city : "\(event.venue)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let distance {
                Text(distance < 10 ? String(format: "%.1f km", distance) : String(format: "%.0f km", distance))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
