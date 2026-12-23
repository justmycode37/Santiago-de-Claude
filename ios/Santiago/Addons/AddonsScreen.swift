import SwiftUI

/// Settings › Add-ons: every add-on of the catalog. Not installed: "Get" installs it and switches it on. Installed: a switch (off:
/// everything it added goes at once), its own preferences, and "Remove". Removing keeps its saved data on the device
/// (src/extensions/addons-page.ts).
struct AddonsScreen: View {
    @Environment(Addons.self) private var addons
    @Environment(SettingsStore.self) private var store
    @Environment(FareStore.self) private var fares

    @State private var removing: Addon?
    @State private var clearTrips = false

    var body: some View {
        List {
            Section {} footer: { Text("Removing an add-on keeps its saved data on this device.") }
            if !addons.installed.isEmpty {
                Section { EmptyView() } header: { Text("Installed") }
                ForEach(addons.installed) { addon in
                    Section {
                        installed(addon)
                    }
                }
            }
            if !addons.available.isEmpty {
                Section("Available") {
                    ForEach(addons.available) { addon in available(addon) }
                }
            }
        }
        .navigationTitle("Add-ons")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(removing.map { Text("Remove \(store.t($0.name))?") } ?? Text(""),
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("Remove", role: .destructive) { if let a = removing { addons.remove(a) }; removing = nil }
        } message: {
            Text("Everything it added goes. Its saved data stays on this device.")
        }
    }

    // MARK: Installed

    @ViewBuilder
    private func installed(_ addon: Addon) -> some View {
        Toggle(isOn: Binding(get: { addons.isEnabled(addon) }, set: { addons.setEnabled(addon, $0) })) {
            HStack(spacing: 12) {
                AddonIcon(addon: addon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(addon.name)).font(.headline)
                    Text(LocalizedStringKey(addon.summary)).font(.footnote).foregroundStyle(.secondary)
                }
            }
        }
        DisclosureGroup("About this add-on") {
            Text(LocalizedStringKey(addon.details)).font(.footnote).foregroundStyle(.secondary)
        }
        if addons.isEnabled(addon) { preferences(addon) }
        Button("Remove", role: .destructive) { removing = addon }
            .accessibilityLabel("Remove \(store.t(addon.name))")
    }

    private func available(_ addon: Addon) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                AddonIcon(addon: addon)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(addon.name)).font(.headline)
                    Text(LocalizedStringKey(addon.summary)).font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Get") { addons.install(addon) }
                    .buttonStyle(.borderedProminent)
                    .accessibilityLabel("Get \(store.t(addon.name))")
            }
            DisclosureGroup("About this add-on") {
                Text(LocalizedStringKey(addon.details)).font(.footnote).foregroundStyle(.secondary)
            }
            .font(.subheadline)
        }
        .padding(.vertical, 2)
    }

    // MARK: What each add-on adds to Settings

    @ViewBuilder
    private func preferences(_ addon: Addon) -> some View {
        @Bindable var store = store
        switch addon {
        case .station3D:
            SettingToggle(title: "3D stations when tilted", note: "Train stations as outlines, outside and in, and your walk at its floors.",
                          symbol: "cube.transparent", color: .navy, isOn: $store.settings.stations3dMap)
            SettingToggle(title: "First-person walk-through", note: "The 3D station view offers a walk-through from your eye level.",
                          symbol: "eye.fill", color: .navy, isOn: $store.settings.firstPerson)
        case .ar, .hiking:
            EmptyView()
        case .ski:
            OutdoorSettings(sport: .ski)
        case .mtb:
            OutdoorSettings(sport: .mtb)
        case .events:
            SettingToggle(title: "Community events", note: "Show events on the map.", symbol: "calendar", color: .tang,
                          isOn: layerBinding(.events))
            NavigationLink { EventsScreen() } label: { SettingLabel(title: "Events", note: "The list, nearest first", symbol: "list.bullet", color: .tang) }
            Text("Events for you").font(.subheadline.weight(.semibold)).padding(.top, 4)
            SettingToggle(title: "Blind or low vision", note: "Events and groups for blind and low-vision people.", symbol: "eye.fill", color: .rose,
                          isOn: $store.settings.lowVision)
            SettingToggle(title: "Free food", symbol: "fork.knife", color: .tang, isOn: $store.settings.freeFood)
            SettingToggle(title: "Women’s groups", symbol: "person.fill", color: .rose, isOn: $store.settings.women)
            SettingToggle(title: "Adaptive sport", note: "Sport for disabled people.", symbol: "figure.roll", color: .sun,
                          isOn: $store.settings.adaptiveSport)
            Text("You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event.")
                .font(.footnote).foregroundStyle(.secondary)
        case .places:
            let shown = MapGroup.placeGroups.filter { !store.settings.mapHidden.contains($0.rawValue) }.count
            NavigationLink { MapLayersScreen() } label: {
                HStack {
                    SettingLabel(title: "Map layers", symbol: "square.3.layers.3d", color: .rose)
                    Spacer()
                    Text("\(shown) of \(MapGroup.placeGroups.count)").foregroundStyle(.secondary)
                }
            }
        case .fares:
            @Bindable var fares = fares
            SettingToggle(title: "Trip history", note: "Save rides you confirm on this device for fare suggestions.", symbol: "ticket.fill", color: .navy,
                          isOn: $store.settings.fareTracking)
            if store.settings.fareTracking {
                NavigationLink { FareSuggestionsScreen() } label: {
                    HStack {
                        SettingLabel(title: "Fare suggestions", symbol: "chart.bar.fill", color: .navy)
                        Spacer()
                        Text(fares.trips.isEmpty ? "See how your saved trips compare"
                             : "\(fares.trips.count) saved \(fares.trips.count == 1 ? "trip" : "trips")")
                            .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                    }
                }
            } else if !fares.trips.isEmpty {
                // trips stay when they are no longer kept: they can be cleared from here
                Button("Clear saved trips", role: .destructive) { clearTrips = true }
                    .confirmationDialog("Clear all confirmed trips saved on this device?", isPresented: $clearTrips, titleVisibility: .visible) {
                        Button("Clear saved trips", role: .destructive) { fares.clear() }
                    }
            }
            if store.settings.devOptions {
                SettingToggle(title: "Dummy trips", note: "Fill trip history with four weeks of Bern ↔ Zürich commutes. Turning it off removes them; your own trips stay.",
                              isOn: Binding(get: { fares.hasDummy }, set: { on in
                                  if on { store.settings.fareTracking = true }
                                  fares.setDummy(on)
                              }))
            }
        }
    }

    /// A switch for a map group: on = not in `mapHidden`.
    private func layerBinding(_ group: MapGroup) -> Binding<Bool> {
        Binding(get: { !store.settings.mapHidden.contains(group.rawValue) }, set: { on in
            var hidden = store.settings.mapHidden.filter { $0 != group.rawValue }
            if !on { hidden.append(group.rawValue) }
            store.settings.mapHidden = MapGroup.allCases.map(\.rawValue).filter(hidden.contains)
        })
    }
}

/// The add-on's tile: its colour with a glyph.
struct AddonIcon: View {
    let addon: Addon

    var body: some View {
        Image(systemName: addon.symbol)
            .font(.system(size: 18, weight: .semibold))
            .foregroundStyle(addon.ink)
            .frame(width: 40, height: 40)
            .background(addon.color, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityHidden(true)
    }
}
