import SwiftUI

/// Settings › Add-ons: a card for each one, with its switch or "Get", what it is about and its own settings
/// (src/extensions/addons-page.ts, `#addonsPage` in index.html).
struct AddonsScreen: View {
    /// The one the page opens at.
    var first: Addon?
    @Environment(Addons.self) private var addons
    /// The map's layers are open from the start: for a picture.
    static var opensMapLayers = false

    var body: some View {
        ScrollViewReader { scroll in
            SetPage(Text("Add-ons")) {
                SetFoot("Removing an add-on keeps its saved data on this device.").padding(.top, -8).padding(.bottom, 16)
                group("Installed", addons.installed)
                group("Available", addons.available)
            }
            .task {
                guard let first else { return }
                await Task.yield() // (the cards are there)
                scroll.scrollTo(first, anchor: .top)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: addons.on)
    }

    @ViewBuilder
    private func group(_ title: LocalizedStringKey, _ all: [Addon]) -> some View {
        if !all.isEmpty {
            SetHead(title)
            SetGroup {
                ForEach(all) { addon in
                    AddonCard(addon: addon).id(addon)
                        .overlay(alignment: .top) { if addon != all.first { Palette.hair.frame(height: 0.5) } }
                }
            }
        }
    }
}

/// One add-on (`.addon`).
private struct AddonCard: View {
    let addon: Addon
    @Environment(Addons.self) private var addons
    @Environment(SettingsStore.self) private var store
    @State private var asksToRemove = false
    @State private var isAboutOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            head
            VStack(alignment: .leading, spacing: 0) {
                about
                if store.settings.devOptions, let use = addon.engineUse {
                    Text(verbatim: "● Kante engine: \(use)").type(13, line: 18.2).foregroundStyle(Palette.barSecondary).padding(.top, 8)
                }
                if let problem = addon.problem { Text(problem).type(13, line: 18.2).foregroundStyle(Color(hex: 0xE5484D)).padding(.top, 8) }
                if addons.isInstalled(addon) { remove }
            }
            .padding(.leading, 46)
            if addons.isEnabled(addon) { AddonPreferences(addon: addon) }
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 16)
    }

    private var head: some View {
        HStack(spacing: 14) {
            IconTile(icon: addon.icon)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: addon.name).type(17, 600, line: 21.25).foregroundStyle(Palette.barText)
                Text(addon.summary).type(13, line: 17.55).foregroundStyle(Palette.barSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            if addons.isInstalled(addon), addon.problem == nil {
                Toggle(isOn: Binding(get: { addons.isEnabled(addon) }, set: { addons.setEnabled(addon, $0) })) { EmptyView() }
                    .toggleStyle(WebSwitch(isAlone: true))
                    .accessibilityLabel(Text(verbatim: addon.name))
            } else {
                Button("Get") { Haptics.play(.success); addons.install(addon) }
                    .buttonStyle(GetStyle())
                    .disabled(addon.problem != nil)
                    .accessibilityLabel("Get \(addon.name)")
            }
        }
    }

    @ViewBuilder
    private var about: some View {
        AboutAddon(isOpen: $isAboutOpen) {
            Text(addon.details).type(14, line: 19.6).fixedSize(horizontal: false, vertical: true).padding(.vertical, 14)
        }
        .accessibilityHint(Text(verbatim: addon.name))
    }

    private var remove: some View {
        Button("Remove") { asksToRemove = true }
            .type(15)
            .buttonStyle(.setButton)
            .frame(minHeight: 44)
            .padding(.top, 8)
            .accessibilityLabel("Remove \(addon.name)")
            .alert(Text("Remove \(addon.name)?"), isPresented: $asksToRemove) {
                Button("Remove", role: .destructive) { Haptics.play(.success); addons.remove(addon) }
                Button("Cancel", role: .cancel) {}
            }
    }
}

/// `.addon-get`
private struct GetStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt(nil).buttonStyle(Look()) }

    private struct Look: ButtonStyle {
        @Environment(\.isEnabled) private var isEnabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.type(15, 600).lineLimit(1).foregroundStyle(Palette.accentInk)
                .padding(.horizontal, 14).frame(minWidth: 72, minHeight: 32)
                .background(Palette.spFill, in: Capsule(style: .circular))
                .contentShape(Rectangle().inset(by: -6))
                .opacity(configuration.isPressed ? 0.55 : isEnabled ? 1 : 0.5)
        }
    }
}

/// What an add-on that is on adds to the settings, under its card (`.addon-prefs`).
private struct AddonPreferences: View {
    let addon: Addon

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            switch addon {
            case .station3D: StationPreferences()
            case .events: EventPreferences()
            case .places: MapLayers()
            case .fares: FarePreferences()
            case .ski: SportPreferences(sport: .ski)
            case .mtb: SportPreferences(sport: .mtb)
            case .ar, .hiking: EmptyView()
            }
        }
        .padding(.top, addon == .ar || addon == .hiking ? 0 : 12)
    }
}

private struct StationPreferences: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SetGroup {
            SetSwitch(WebIcon.Preference.firstPerson, Text("First-person walk-through"), note: Text("In the 3D station view, a button to walk the way at eye height."),
                      isOn: $store.settings.firstPerson)
        }
    }
}

private struct EventPreferences: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        @Bindable var store = store
        SetGroup {
            SetSwitch(MapGroup.events.icon, Text("Events on the map"), note: MapGroup.events.note.map { Text(LocalizedStringKey($0)) }, isOn: $store.settings.shows(.events))
            NavigationLink(value: SettingsPlace.events) { SetRow(WebIcon.K.list.on(Palette.navy), Text("All events")) { SetChevron() } }.buttonStyle(.setRow)
        }
        SetHead("Events for you")
        SetGroup {
            SetSwitch(WebIcon.Preference.lowVision, Text("Blind or low vision"), note: Text("Events and groups for blind and low-vision people."), isOn: $store.settings.lowVision)
            SetSwitch(WebIcon.Event.food.on(Palette.tang), Text("Free food"), isOn: $store.settings.freeFood)
            SetSwitch(WebIcon.Preference.women, Text("Women’s groups"), isOn: $store.settings.women)
            SetSwitch(WebIcon.Event.sport.on(Palette.sun), Text("Adaptive sport"), note: Text("Sport for disabled people."), isOn: $store.settings.adaptiveSport)
        }
        SetFoot("You see events matching any option you turn on, and language courses with “New to Switzerland”. With all off, you see every event.")
    }
}

private struct FarePreferences: View {
    @Environment(SettingsStore.self) private var store
    @Environment(FareStore.self) private var fares
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @State private var asksToClear = false

    var body: some View {
        @Bindable var store = store
        SetGroup {
            SetSwitch(WebIcon.Preference.tripHistory, Text("Trip history"), note: Text("Save rides you confirm on this device for fare suggestions."), isOn: $store.settings.fareTracking)
            if store.settings.fareTracking {
                Button { app.fareDialog = .suggestions } label: {
                    SetRow(nil, Text("Fare suggestions"), note: fares.trips.isEmpty ? Text("See how your saved trips compare") : Text("\(fares.trips.count) saved trips")) { SetChevron() }
                }
                .buttonStyle(.setRow)
            } else if !fares.trips.isEmpty { // (trips stay when they are no longer kept: they can be cleared from here)
                SetAction("Clear saved trips") { asksToClear = true }
                    .alert(Text("Clear all confirmed trips saved on this device?"), isPresented: $asksToClear) {
                        Button("Clear saved trips", role: .destructive) {
                            fares.clear()
                            search.closeNotice() // (its "Undo" is of what is erased now)
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        }
    }
}

/// "Map layers": a row that opens the switches of the groups of places under it (`#setMapBox`). What is off is kept in `Settings.mapHidden`.
private struct MapLayers: View {
    @Environment(SettingsStore.self) private var store
    @Environment(PlacesStore.self) private var places
    @State private var isOpen = AddonsScreen.opensMapLayers

    var body: some View {
        @Bindable var store = store
        let groups = MapGroup.placeGroups, shown = groups.filter(store.settings.shows).count
        SetGroup {
            Button { isOpen.toggle() } label: {
                SetRow(WebIcon.Settings.mapLayers, Text("Map layers")) {
                    SetValue(Text("\(shown) of \(groups.count)"))
                    SetChevron().rotationEffect(.degrees(isOpen ? 90 : 0))
                }
            }
            .buttonStyle(.setRow)
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
        }
        if isOpen {
            SetHead(Text("Shown on the map")) {
                Button(shown == groups.count ? "Hide all" : "Show all") { store.settings.showPlaces(shown < groups.count) }
            }
            SetGroup {
                ForEach(groups) { group in
                    SetSwitch(group.icon, Text(LocalizedStringKey(group.label)), note: group.note.map { Text(LocalizedStringKey($0)) }, isOn: $store.settings.shows(group))
                }
            }
            if places.failed { SetFoot(Text("Places could not be loaded.").foregroundStyle(Palette.alert)) }
            SetFoot("Show these layers from the map menu.")
            SetFoot("Sources, merged and shortened by us: © [OpenStreetMap](https://www.openstreetmap.org/copyright) contributors (ODbL), opentransportdata.swiss, SBB, Velospot, Kanton Bern, the cities of Bern, Zürich, Geneva, Luzern and Zug, Kanton Basel-Stadt and Stadt St.Gallen ([CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)), and swisstopo (Amtliches Gebäudeadressverzeichnis) for addresses.")
        }
    }
}

extension Binding<Settings> {
    /// The switch of a group on the map.
    func shows(_ group: MapGroup) -> Binding<Bool> { Binding<Bool> { wrappedValue.shows(group) } set: { wrappedValue.show(group, $0) } }
}

/// "About this add-on", which opens what is under it (the web's `details`), with its triangle.
private struct AboutAddon<Content: View>: View {
    @Binding var isOpen: Bool
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: {
                HStack(spacing: 7) {
                    Path { $0.addLines([CGPoint(x: 0, y: 0), CGPoint(x: 8, y: 4.5), CGPoint(x: 0, y: 9)]) }.fill().frame(width: 8, height: 9).rotationEffect(.degrees(isOpen ? 90 : 0))
                    Text("About this add-on").type(14, line: 19.6)
                }
                .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.feltPlain)
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            if isOpen { content }
        }
        .foregroundStyle(Palette.barText)
    }
}
