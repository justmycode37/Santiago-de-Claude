import AppIntents
import SwiftUI
import WidgetKit

/// The saved places on the Home Screen: a tap plans the trip there.
struct PlacesWidget: Widget {
    static let kind = OutsideKind.places

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: Self.kind, intent: PlacesSettings.self, provider: PlacesTimeline()) { PlacesView(entry: $0) }
            .configurationDisplayName("Saved places")
            .description("Home, Work and the places you starred. A tap plans the trip there.")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

struct PlacesSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Saved places"
    @Parameter(title: "Places", description: "Without a choice: Home, Work and the places starred first.", size: [.systemSmall: 1, .systemMedium: 4]) var places: [SavedPlaceEntity]?
}

struct PlacesEntry: TimelineEntry {
    var date: Date
    var places: [PlaceShown]
    var words: OutsideWords
    var isRightToLeft = false
    /// The iPhone has not been unlocked since its restart: grey bars, not "nothing saved".
    var isLocked = false
}

struct PlacesTimeline: AppIntentTimelineProvider {
    private func entry(_ chosen: [String], _ context: Context) -> PlacesEntry {
        let isLocked = !OutsideStore.shared.isOpen, state = OutsideStore.shared.state
        return PlacesEntry(date: .now, places: PlaceShown.list(state, chosen: chosen, limit: context.family == .systemSmall ? 1 : 4), words: state.words, isRightToLeft: state.isRightToLeft, isLocked: isLocked)
    }
    func placeholder(in context: Context) -> PlacesEntry { entry([], context) }
    func snapshot(for settings: PlacesSettings, in context: Context) async -> PlacesEntry { entry(settings.places?.map(\.id) ?? [], context) }
    /// It changes only with the app, which then has it drawn again; before the first unlock it is not known yet what it is.
    func timeline(for settings: PlacesSettings, in context: Context) async -> Timeline<PlacesEntry> {
        let e = entry(settings.places?.map(\.id) ?? [], context)
        return Timeline(entries: [e], policy: e.isLocked ? .after(.now.addingTimeInterval(OutsideStore.lockedS)) : .never)
    }
}

struct PlacesView: View {
    let entry: PlacesEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        Group {
            if family == .systemSmall, let p = entry.places.first { PlaceSmall(place: p, words: entry.words).widgetURL(p.link.url) } else { PlacesMedium(places: entry.places, words: entry.words) }
        }
        .redacted(reason: entry.isLocked ? .placeholder : [])
        .environment(\.layoutDirection, entry.isRightToLeft ? .rightToLeft : .leftToRight)
        .containerBackground(Palette.sheet, for: .widget)
    }
}

#Preview("Small", as: .systemSmall) { PlacesWidget() } timeline: { PlacesEntry(date: .now, places: PlaceShown.list(.none, chosen: [], limit: 1), words: .own) }
#Preview("Medium", as: .systemMedium) { PlacesWidget() } timeline: { PlacesEntry(date: .now, places: PlaceShown.list(.none, chosen: [], limit: 4), words: .own) }
