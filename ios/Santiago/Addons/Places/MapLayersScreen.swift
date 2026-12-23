import SwiftUI

/// Places on the map › Map layers: one switch per group of places (src/settings.ts, "Shown on the map"). What is off is kept in
/// `Settings.mapHidden`.
struct MapLayersScreen: View {
    @Environment(SettingsStore.self) private var store
    @Environment(PlacesStore.self) private var places

    private var hiddenGroups: [MapGroup] { MapGroup.placeGroups.filter { store.settings.mapHidden.contains($0.rawValue) } }

    var body: some View {
        GroupedList {
            Section {
                ForEach(MapGroup.placeGroups) { group in
                    Toggle(isOn: binding(group)) {
                        HStack(spacing: 12) {
                            SettingIcon(symbol: PlaceGlyph.symbol(group.glyph))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(LocalizedStringKey(group.label))
                                if let note = group.note { Text(LocalizedStringKey(note)).font(.footnote).foregroundStyle(.secondary) }
                            }
                        }
                    }
                }
            } header: {
                Text("Shown on the map")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Icons show when you zoom in. Tap one for its card.")
                    Text("Sources, merged and shortened by us: © OpenStreetMap contributors (ODbL), opentransportdata.swiss, SBB, Velospot, Kanton Bern, the cities of Zürich, Basel, Geneva, Luzern, St. Gallen, Zug and Biel, and Kanton Basel-Landschaft.")
                    if places.failed { Text("Places could not be loaded.").foregroundStyle(Palette.alert) }
                }
            }
        }
        .navigationTitle(Text("Map layers"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(hiddenGroups.isEmpty ? "Hide all" : "Show all") { Haptics.play(.toggle(!hiddenGroups.isEmpty)); setAll(shown: !hiddenGroups.isEmpty) }
            }
        }
    }

    private func binding(_ group: MapGroup) -> Binding<Bool> {
        Binding(get: { !store.settings.mapHidden.contains(group.rawValue) }, set: { on in
            var hidden = store.settings.mapHidden.filter { $0 != group.rawValue }
            if !on { hidden.append(group.rawValue) }
            store.settings.mapHidden = MapGroup.allCases.map(\.rawValue).filter(hidden.contains)
        })
    }

    /// All or none of the groups of places shown; the events switch stays as it is.
    private func setAll(shown: Bool) {
        let others = store.settings.mapHidden.filter { MapGroup(rawValue: $0) == .events }
        let hidden = shown ? [] : MapGroup.placeGroups.map(\.rawValue)
        store.settings.mapHidden = MapGroup.allCases.map(\.rawValue).filter { (others + hidden).contains($0) }
    }
}
