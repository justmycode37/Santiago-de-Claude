import AVFoundation
import SwiftUI

/// Settings › Add-ons, like the App Store's list: what is on this iPhone with its switch, what can be got with "Get". A tap
/// opens the add-on's page (src/extensions/addons-page.ts).
struct AddonsScreen: View {
    @Environment(Addons.self) private var addons
    @State private var removing: Addon?

    var body: some View {
        List {
            if !addons.installed.isEmpty {
                Section {
                    ForEach(addons.installed) { addon in
                        row(addon)
                            .swipeActions { Button("Remove", role: .destructive) { removing = addon }.tint(.red) }
                            .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { removing = addon } }
                    }
                } header: { Text("Installed") } footer: { Text("Removing an add-on keeps its saved data on this device.") }
            }
            if !addons.available.isEmpty {
                Section {
                    ForEach(addons.available) { row($0) }
                } header: { Text("Available") } footer: {
                    if addons.installed.isEmpty { Text("The map, search, journeys and live departures work without any add-on.") }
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
            AddonHead(addon: addon, size: 52) { AddonControl(addon: addon) }
        }
        .navigationLinkIndicatorVisibility(.hidden)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 64 }
        .padding(.vertical, 2)
    }
}

/// The page of an add-on: Get or its switch, what it does, what it needs, its own settings, and Remove.
struct AddonDetailScreen: View {
    let addon: Addon
    @Environment(Addons.self) private var addons
    @Environment(SettingsStore.self) private var store
    @State private var removing: Addon?

    var body: some View {
        List {
            Section {
                AddonHead(addon: addon, size: 76, large: true) { AddonControl(addon: addon) }
                    .padding(.vertical, 4)
                if let problem = addon.problem {
                    Label { Text(problem) } icon: { Image(systemName: "exclamationmark.circle") }
                        .font(.footnote).foregroundStyle(Palette.alert)
                }
            }
            if addons.isEnabled(addon) { AddonPreferences(addon: addon) }
            Section {
                Text(addon.details)
            } header: { Text("About this add-on") }
            if !addon.needs.isEmpty {
                Section {
                    ForEach(addon.needs, id: \.self) { need in
                        SettingLabel(title: need.title, note: need.note, symbol: need.symbol, color: need.color)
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
        .navigationTitle(Text(LocalizedStringKey(addon.name)))
        .navigationBarTitleDisplayMode(.inline)
        .removeAddon($removing)
    }
}

/// An add-on's icon, name and line, with its button or switch at the end (below, at the largest text sizes).
private struct AddonHead<Control: View>: View {
    let addon: Addon
    let size: CGFloat
    var large = false
    @ViewBuilder var control: () -> Control
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            AddonIcon(addon: addon, size: size)
            VStack(alignment: .leading, spacing: 2) {
                Text(LocalizedStringKey(addon.name)).font(large ? .title2.bold() : .body.weight(.semibold))
                Text(addon.summary).font(large ? .subheadline : .footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            control()
        }
    }
}

/// "Get", or the switch of an add-on that is there.
private struct AddonControl: View {
    let addon: Addon
    @Environment(Addons.self) private var addons

    var body: some View {
        if addons.isInstalled(addon) {
            Toggle(isOn: Binding(get: { addons.isEnabled(addon) }, set: { addons.setEnabled(addon, $0) })) { Text(LocalizedStringKey(addon.name)) }
                .labelsHidden()
                .sensoryFeedback(.selection, trigger: addons.isEnabled(addon))
        } else {
            Button { addons.install(addon) } label: { Text("Get").font(.subheadline.bold()).textCase(.uppercase).padding(.horizontal, 6) }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .tint(Palette.accentInk)
                .disabled(addon.problem != nil)
                .accessibilityLabel("Get \(AppText.string(addon.name))")
        }
    }
}

private extension View {
    /// Asks before an add-on is removed.
    func removeAddon(_ addon: Binding<Addon?>) -> some View { modifier(RemoveAddon(addon: addon)) }
}

private struct RemoveAddon: ViewModifier {
    @Binding var addon: Addon?
    @Environment(Addons.self) private var addons

    func body(content: Content) -> some View {
        content.alert(addon.map { Text("Remove \(AppText.string($0.name))?") } ?? Text(verbatim: ""),
                      isPresented: Binding(get: { addon != nil }, set: { if !$0 { addon = nil } }), presenting: addon) { a in
            Button("Remove", role: .destructive) { withAnimation { addons.remove(a) } }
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
    @State private var clearTrips = false

    var body: some View {
        @Bindable var store = store
        switch addon {
        case .station3D:
            Section {
                SettingToggle(title: "First-person walk-through", note: "The 3D station view offers a walk-through from your eye level.",
                              symbol: "eye.fill", isOn: $store.settings.firstPerson)
            } header: { Text("Settings") }
        case .ar, .hiking:
            EmptyView()
        case .ski:
            Section { OutdoorSettings(sport: .ski) } header: { Text("Settings") }
        case .mtb:
            Section { OutdoorSettings(sport: .mtb) } header: { Text("Settings") }
        case .events:
            Section {
                SettingToggle(title: "Community events", note: "Show events on the map.", symbol: "calendar", color: .tang, isOn: layerBinding(.events))
                NavigationLink(value: SettingsPlace.events) { SettingLabel(title: "All events", symbol: "list.bullet") }
            } header: { Text("Settings") }
            Section {
                SettingToggle(title: "Blind or low vision", note: "Events and groups for blind and low-vision people.", symbol: "eye.fill", color: .rose,
                              isOn: $store.settings.lowVision)
                SettingToggle(title: "Free food", symbol: "fork.knife", color: .tang, isOn: $store.settings.freeFood)
                SettingToggle(title: "Women’s groups", symbol: "person.fill", color: .rose, isOn: $store.settings.women)
                SettingToggle(title: "Adaptive sport", note: "Sport for disabled people.", symbol: "figure.roll", color: .sun,
                              isOn: $store.settings.adaptiveSport)
            } header: { Text("Events for you") } footer: {
                Text("You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event.")
            }
        case .places:
            let shown = MapGroup.placeGroups.filter { !store.settings.mapHidden.contains($0.rawValue) }.count
            Section {
                NavigationLink(value: SettingsPlace.mapLayers) {
                    SettingValue(title: "Map layers", value: Text("\(shown) of \(MapGroup.placeGroups.count)"), symbol: "square.3.layers.3d", color: .rose)
                }
            } header: { Text("Settings") }
        case .fares:
            Section {
                SettingToggle(title: "Trip history", note: "Save rides you confirm on this device for fare suggestions.", symbol: "ticket.fill",
                              isOn: $store.settings.fareTracking)
                if store.settings.fareTracking {
                    NavigationLink(value: SettingsPlace.fares) {
                        SettingLabel(title: "Fare suggestions", note: fares.trips.isEmpty ? "See how your saved trips compare" : "\(fares.trips.count) saved trips",
                                     symbol: "chart.bar.fill", color: .rose)
                    }
                } else if !fares.trips.isEmpty { // (trips stay when they are no longer kept: they can be cleared from here)
                    Button("Clear saved trips", role: .destructive) { clearTrips = true }
                        .confirmationDialog(Text("Clear all confirmed trips saved on this device?"), isPresented: $clearTrips, titleVisibility: .visible) {
                            Button("Clear saved trips", role: .destructive) { fares.clear() }
                        }
                }
            } header: { Text("Settings") }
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
    var size: CGFloat = 40

    var body: some View {
        Image(systemName: addon.symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(addon.color.ink)
            .frame(width: size, height: size)
            .background(addon.color.fill.gradient, in: RoundedRectangle(cornerRadius: size * 0.225, style: .continuous))
            .accessibilityHidden(true)
    }
}
