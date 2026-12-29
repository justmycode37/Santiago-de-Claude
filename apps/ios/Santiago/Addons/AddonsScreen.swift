import AVFoundation
import SwiftUI

/// Settings › Add-ons: what is on this iPhone with its switch, and what there is more of with a plus. A tap opens the
/// add-on's page (apps/web/src/extensions/addons-page.ts).
struct AddonsScreen: View {
    @Environment(Addons.self) private var addons
    @State private var removing: Addon?

    var body: some View {
        GroupedList {
            if !addons.installed.isEmpty {
                Section {
                    ForEach(addons.installed) { addon in
                        row(addon)
                            .swipeActions {
                                Button("Remove", role: .destructive) { removing = addon }.tint(Palette.alertGround)
                            }
                            .contextMenu {
                                Button("Remove", systemImage: "trash", role: .destructive) { removing = addon }
                            }
                    }
                } header: { Text("On this iPhone") }
            }
            if !addons.available.isEmpty {
                Section {
                    ForEach(addons.available) { row($0) }
                } header: { Text("More") } footer: {
                    if addons.installed
                        .isEmpty { Text("The map, search, journeys and live departures work without any add-on.") }
                }
            }
        }
        .animation(.snappy, value: addons.on)
        .navigationTitle(Text("Add-ons"))
        .navigationBarTitleDisplayMode(.inline)
        .removeAddon($removing)
    }

    private func row(_ addon: Addon) -> some View {
        NavigationLink(value: SettingsPlace.addon(addon)) {
            AddonHead(addon: addon) { AddonControl(addon: addon) }
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .padding(.vertical, 4)
    }
}

/// The page of an add-on: its switch or the plus, what it does, what it needs, its own settings, and Remove.
struct AddonDetailScreen: View {
    let addon: Addon
    @Environment(Addons.self) private var addons
    @Environment(SettingsStore.self) private var store
    @State private var removing: Addon?

    var body: some View {
        GroupedList {
            Section {
                AddonHead(addon: addon, large: true) { AddonControl(addon: addon) }
                    .padding(.vertical, 4)
                if let problem = addon.problem {
                    Label { Text(problem) } icon: { Image(systemName: "exclamationmark.circle") }
                        .font(.footnote).foregroundStyle(Palette.alert)
                }
            }
            if addons.isEnabled(addon) { AddonPreferences(addon: addon) }
            Section {
                Text(addon.details).wholeText()
            } header: { Text("About this add-on") }
            if !addon.needs.isEmpty {
                Section {
                    ForEach(addon.needs, id: \.self) { need in
                        SettingLabel(title: need.title, note: need.note(addon), symbol: need.symbol)
                    }
                } header: { Text("What it needs") }
            }
            if store.settings.devOptions, let use = addon.engineUse {
                Section { Text(verbatim: "Kante engine: \(use)").font(.footnote).foregroundStyle(.secondary) }
            }
            if addons.isInstalled(addon) {
                Section {
                    Button("Remove add-on", role: .destructive) { removing = addon }
                } footer: { Text("Removing an add-on keeps its saved data on this device.") }
            }
        }
        .animation(.snappy, value: addons.on)
        .navigationTitle(Text(verbatim: addon.name))
        .navigationBarTitleDisplayMode(.inline)
        .removeAddon($removing)
    }
}

/// An add-on's icon, name and line, with its switch or the plus at the end (below, at the largest text sizes, where the icon goes).
private struct AddonHead<Control: View>: View {
    let addon: Addon
    var large = false
    @ViewBuilder var control: () -> Control
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize
            .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) :
            AnyLayout(HStackLayout(spacing: 12))
        layout {
            Image(systemName: addon.symbol).font(large ? .largeTitle : .title3).foregroundStyle(.primary)
                .rowSymbol(width: large ? 52 : 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: addon.name).font(large ? .title2.bold() : .body)
                // (what it is for, or why it cannot be had here; its page says both)
                Text(large ? addon.summary : addon.problem ?? addon.summary).font(large ? .subheadline : .footnote)
                    .foregroundStyle(.secondary).wholeText()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            control()
        }
    }
}

/// The switch of an add-on that is there, a plus for one that is not, nothing where this device cannot have it.
private struct AddonControl: View {
    let addon: Addon
    @Environment(Addons.self) private var addons

    var body: some View {
        if addon.problem != nil {
            EmptyView()
        } else if addons.isInstalled(addon) {
            Toggle(isOn: Binding(get: { addons.isEnabled(addon) }, set: { addons.setEnabled(addon, $0) })) {
                Text(verbatim: addon.name)
            }
            .labelsHidden()
        } else {
            Button { Haptics.play(.success); addons.install(addon) } label: {
                Image(systemName: "plus")
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(Palette.accentInk)
                    .frame(width: 34, height: 34)
                    .background(.fill.tertiary, in: Circle())
                    .padding(5).contentShape(Circle()).padding(-5) // (44 pt to tap)
            }
            .buttonStyle(PressFade())
            .accessibilityLabel("Add \(addon.name)")
        }
    }
}

private extension View {
    /// Asks before an add-on is removed.
    func removeAddon(_ addon: Binding<Addon?>) -> some View {
        modifier(RemoveAddon(addon: addon))
    }
}

private struct RemoveAddon: ViewModifier {
    @Binding var addon: Addon?
    @Environment(Addons.self) private var addons

    func body(content: Content) -> some View {
        content.alert(addon.map { Text("Remove \($0.name)?") } ?? Text(verbatim: ""),
                      isPresented: Binding(get: { addon != nil }, set: { if !$0 { addon = nil } }),
                      presenting: addon)
        { a in
            Button("Remove", role: .destructive) { Haptics.play(.success); withAnimation { addons.remove(a) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Everything it added goes. Its saved data stays on this device.")
        }
    }
}

/// What each add-on adds to Settings, as sections of its page.
struct AddonPreferences: View {
    let addon: Addon
    @Environment(SettingsStore.self) private var store
    @Environment(FareStore.self) private var fares
    @Environment(SearchStore.self) private var search
    @State private var clearTrips = false

    var body: some View {
        @Bindable var store = store
        switch addon {
        case .station3D:
            Section {
                SettingToggle(
                    title: "First-person walk-through",
                    note: "The 3D station view offers a walk-through from your eye level.",
                    symbol: "eye",
                    isOn: $store.settings.firstPerson
                )
            } header: { Text("Settings") }
        case .ar, .hiking:
            EmptyView()
        case .ski:
            OutdoorSettings(sport: .ski)
        case .mtb:
            OutdoorSettings(sport: .mtb)
        case .events:
            Section {
                SettingToggle(title: "Show events on the map", symbol: "calendar", isOn: layerBinding(.events))
                NavigationLink(value: SettingsPlace.events) { SettingLabel(title: "All events", symbol: "list.bullet") }
            } header: { Text("Settings") }
            Section {
                SettingToggle(title: "Blind or low vision", symbol: "eye", isOn: $store.settings.lowVision)
                SettingToggle(title: "Free food", symbol: "fork.knife", isOn: $store.settings.freeFood)
                SettingToggle(title: "Women’s groups", symbol: "person", isOn: $store.settings.women)
                SettingToggle(title: "Adaptive sport", note: "Sport for disabled people.", symbol: "figure.roll",
                              isOn: $store.settings.adaptiveSport)
            } header: { Text("Events for you") } footer: {
                Text(
                    "You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event."
                )
            }
        case .places:
            let shown = MapGroup.placeGroups.filter(store.settings.shows).count
            Section {
                NavigationLink(value: SettingsPlace.mapLayers) {
                    SettingValue(
                        title: "Map layers",
                        value: Text("\(shown) of \(MapGroup.placeGroups.count)"),
                        symbol: "square.3.layers.3d"
                    )
                }
            } header: { Text("Settings") }
        case .fares:
            Section {
                SettingToggle(
                    title: "Trip history",
                    note: "Save rides you confirm on this device for fare suggestions.",
                    symbol: "ticket",
                    isOn: $store.settings.fareTracking
                )
                if store.settings.fareTracking {
                    NavigationLink(value: SettingsPlace.fares) {
                        SettingLabel(
                            title: "Fare suggestions",
                            note: fares.trips
                                .isEmpty ? "See how your saved trips compare" : "\(fares.trips.count) saved trips",
                            symbol: "chart.bar"
                        )
                    }
                } else if !fares.trips
                    .isEmpty
                { // (trips stay when they are no longer kept: they can be cleared from here)
                    Button("Clear saved trips", role: .destructive) { clearTrips = true }
                        .confirmationDialog(
                            Text("Clear all confirmed trips saved on this device?"),
                            isPresented: $clearTrips,
                            titleVisibility: .visible
                        ) {
                            Button("Clear saved trips", role: .destructive) {
                                fares.clear()
                                search.closeNotice() // (its "Undo" is of what is erased now)
                            }
                        }
                }
            } header: { Text("Settings") }
        }
    }

    /// A switch for a map group.
    private func layerBinding(_ group: MapGroup) -> Binding<Bool> {
        Binding { store.settings.shows(group) } set: { store.settings.show(group, $0) }
    }
}
