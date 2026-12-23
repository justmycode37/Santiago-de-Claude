import SwiftUI

/// The choices of "Stairs and access": one pick sets the four access settings (src/settings.ts `accessChoice`).
enum AccessChoice: String, CaseIterable, Identifiable {
    case any, fewer, noEsc, both, stepFree, wheelchair
    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .any: return "No preference"
        case .fewer: return "Fewer stairs"
        case .noEsc: return "No escalators"
        case .both: return "Fewer stairs, no escalators"
        case .stepFree: return "Step-free"
        case .wheelchair: return "Wheelchair accessible"
        }
    }

    init(_ s: Settings) {
        self = s.wheelchair ? .wheelchair : s.stepFree ? .stepFree
            : s.noEscalators ? (s.fewerStairs ? .both : .noEsc) : s.fewerStairs ? .fewer : .any
    }

    func apply(to s: inout Settings) {
        s.wheelchair = self == .wheelchair
        s.stepFree = self == .stepFree
        s.fewerStairs = self == .fewer || self == .both
        s.noEscalators = self == .noEsc || self == .both
    }
}

/// The choices of "Hills".
enum HillChoice: String, CaseIterable, Identifiable {
    case balanced, changes, avoid, ignore
    var id: String { rawValue }

    var label: LocalizedStringKey {
        switch self {
        case .balanced: return "Balanced"
        case .changes: return "Flatter at transfers"
        case .avoid: return "Prefer flatter routes"
        case .ignore: return "Quickest route"
        }
    }

    init(_ s: Settings) { self = s.avoidHills ? .avoid : s.ignoreHills ? .ignore : s.flatterChanges ? .changes : .balanced }

    func apply(to s: inout Settings) {
        s.avoidHills = self == .avoid
        s.ignoreHills = self == .ignore
        s.flatterChanges = self == .changes
    }
}

/// Where Settings can be opened at (`AppModel.openSettings`): one of its sections, or a page of its own.
enum SettingsPlace: Hashable {
    case access, speed, display, about
    case language, addons, addon(Addon), savedPlaces, transport, privacy, credits, developer, fares, events, mapLayers

    var isSection: Bool {
        switch self {
        case .access, .speed, .display, .about: return true
        default: return false
        }
    }
}

/// The page behind a row of Settings.
struct SettingsDestination: View {
    let place: SettingsPlace

    var body: some View {
        switch place {
        case .access, .speed, .display, .about: EmptyView() // (sections of the first page)
        case .language: LanguageScreen()
        case .addons: AddonsScreen()
        case .addon(let addon): AddonDetailScreen(addon: addon)
        case .savedPlaces: SavedPlacesSettings()
        case .transport: TransportTypesScreen()
        case .privacy: PrivacyScreen()
        case .credits: CreditsScreen()
        case .developer: DeveloperScreen()
        case .fares: FareSuggestionsScreen()
        case .events: EventsScreen()
        case .mapLayers: MapLayersScreen()
        }
    }
}

/// The Settings page, as the iPhone's own: personal preferences, walking and accessibility, walking speed, transport types,
/// map and display, and the way into Language, Add-ons, the saved places and Privacy. Everything is saved on this device
/// (src/settings.ts, index.html #settingsPage).
struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var store
    @Environment(Addons.self) private var addons
    @Environment(FareStore.self) private var fares
    @Environment(WalkPace.self) private var pace
    @Environment(SearchStore.self) private var search
    @Environment(\.dismiss) private var dismiss

    @State private var confirmReset = false
    @State private var confirmClearHistory = false
    @State private var historyCleared = false
    @State private var path = NavigationPath()

    var body: some View {
        @Bindable var store = store
        NavigationStack(path: $path) {
            ScrollViewReader { scroll in
                List {
                    topSection
                    personalSection($store.settings)
                    accessSection($store.settings)
                    speedSection($store.settings)
                    travelSection($store.settings)
                    displaySection($store.settings)
                    aboutSection
                    resetSection
                    developerSection($store.settings)
                }
                .task {
                    guard let place = app.settingsPlace else { return }
                    app.settingsPlace = nil
                    guard place.isSection else { return path.append(place) }
                    try? await Task.sleep(for: .milliseconds(350)) // the sheet is up
                    withAnimation { scroll.scrollTo(place, anchor: .top) }
                }
            }
            .navigationTitle(Text("Settings"))
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: SettingsPlace.self) { SettingsDestination(place: $0) }
            // screens of the sheet reached from here (an event of the Events add-on, …)
            .navigationDestination(for: SheetRoute.self) { SheetDestination(route: $0) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(role: .confirm) { dismiss() } label: { Image(systemName: "checkmark") }.accessibilityLabel("Done")
                }
            }
        }
        .sensoryFeedback(.selection, trigger: store.settings)
    }

    // MARK: Sections

    private var topSection: some View {
        Section {
            NavigationLink(value: SettingsPlace.language) {
                SettingValue(title: "Language", value: Text(verbatim: AppText.language.ownName ?? AppText.language.englishName), symbol: "globe")
            }
            NavigationLink(value: SettingsPlace.addons) {
                SettingValue(title: "Add-ons", value: addons.enabledCount > 0 ? Text("\(addons.enabledCount) on") : Text("None"),
                             symbol: "puzzlepiece.extension.fill", color: .rose)
            }
        }
    }

    private func personalSection(_ s: Binding<Settings>) -> some View {
        Section {
            SettingToggle(title: "Half Fare Travelcard", note: "Show reduced prices on journeys.", symbol: "creditcard.fill",
                          isOn: Binding(get: { fares.profile.hasHalfFare == true }, set: { fares.setHalfFare($0) }))
            SettingToggle(title: "New to Switzerland", note: "Migration offices first in the search, and language courses with the Events add-on.",
                          symbol: "suitcase.fill", color: .rose, isOn: s.newcomer)
            NavigationLink(value: SettingsPlace.savedPlaces) {
                SettingLabel(title: "Saved places", note: "Home, Work and the places you star.", symbol: "star.fill", color: .sun)
            }
            SettingToggle(title: "Remember searches", note: "Keep recent places and trips on this device until cleared.",
                          symbol: "clock.arrow.circlepath", isOn: s.searchHistory)
            if search.history.count > 0 {
                Button("Clear search history", role: .destructive) { confirmClearHistory = true }
                    .confirmationDialog(Text("Clear your recent and frequent searches on this device? Your saved places and journeys stay."),
                                        isPresented: $confirmClearHistory, titleVisibility: .visible) {
                        Button("Clear search history", role: .destructive) {
                            withAnimation { search.history.clear(); historyCleared = true }
                            AccessibilityNotification.Announcement(String(localized: "Search history cleared.")).post()
                        }
                    }
            }
        } header: {
            Text("Personal preferences")
        } footer: {
            if historyCleared, search.history.count == 0 { Text("Search history cleared.") }
        }
    }

    private func accessSection(_ s: Binding<Settings>) -> some View {
        Section {
            Picker(selection: Binding(get: { AccessChoice(s.wrappedValue) }, set: { $0.apply(to: &s.wrappedValue) })) {
                ForEach(AccessChoice.allCases) { Text($0.label).tag($0) }
            } label: { SettingLabel(title: "Stairs and access", symbol: "figure.roll") }
                .pickerStyle(.navigationLink)
            SettingToggle(title: "Less time outside", note: "Prefer journeys with less walking and waiting outdoors.", symbol: "cloud.rain.fill",
                          isOn: s.lessOutside)
            Picker(selection: Binding(get: { HillChoice(s.wrappedValue) }, set: { $0.apply(to: &s.wrappedValue) })) {
                ForEach(HillChoice.allCases) { Text($0.label).tag($0) }
            } label: { SettingLabel(title: "Hills", symbol: "mountain.2.fill", color: .rose) }
                .pickerStyle(.navigationLink)
            SettingStepper(title: "Extra change time", symbol: "arrow.left.arrow.right", color: .tang, value: s.extraChangeMin, range: Settings.extraChangeRange)
            SettingStepper(title: "Maximum walk", symbol: "figure.walk", color: .sun, value: s.maxWalkMin, range: Settings.maxWalkRange,
                           step: Settings.maxWalkStep)
            SettingToggle(title: "Vibrate before your stop", note: "While you follow a trip, the phone buzzes once when your stop is next.",
                          symbol: "iphone.radiowaves.left.and.right", isOn: s.alightBuzz)
            SettingToggle(title: "Trip on the lock screen",
                          note: "While you follow a trip, a quiet notification shows its next step, and one with sound if a platform changes or a ride is cancelled.",
                          symbol: "platter.filled.bottom.iphone", isOn: s.tripNotice)
        } header: {
            Text("Walking and accessibility").id(SettingsPlace.access)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if s.wrappedValue.effective.stepFree { Text("Step-free boarding and paths can’t be guaranteed. Check with the operator.") }
                if s.wrappedValue.devOptions {
                    Text("Step-free transfers allow at least 7 minutes, wheelchair transfers 10. Walking times use swisstopo terrain data.")
                }
            }
        }
    }

    private func speedSection(_ s: Binding<Settings>) -> some View {
        Section {
            SpeedSlider(kmh: Binding(get: { s.wrappedValue.walkKmh }, set: { v in
                s.wrappedValue.walkKmh = v
                pace.forget() // you set the speed yourself: measure afresh from here
            }))
            SettingToggle(title: "Adjust to how I walk", note: "Use my measured pace.", symbol: "figure.walk.motion",
                          isOn: Binding(get: { s.wrappedValue.autoSpeed }, set: {
                              s.wrappedValue.autoSpeed = $0
                              if !$0 { pace.forget() } // switched off: delete what was measured
                          }))
        } header: {
            Text("Walking speed").id(SettingsPlace.speed)
        } footer: {
            Label { Text("Pace stays on this device and is deleted when switched off.") } icon: { Image(systemName: "lock.fill").imageScale(.small) }
        }
    }

    private func travelSection(_ s: Binding<Settings>) -> some View {
        Section {
            NavigationLink(value: SettingsPlace.transport) {
                SettingValue(title: "Transport types", value: s.wrappedValue.modes.map { Text("\($0.count) of \(TransportMode.allCases.count)") } ?? Text("All"),
                             symbol: "tram.fill", color: .tang)
            }
        }
    }

    private func displaySection(_ s: Binding<Settings>) -> some View {
        Section {
            Picker(selection: s.appearance) {
                Text("Like your device").tag("system")
                Text("Off").tag("light")
                Text("On").tag("dark")
            } label: { SettingLabel(title: "Dark mode", symbol: "circle.lefthalf.filled") }
            SettingToggle(title: "Live vehicles",
                          note: s.wrappedValue.devOptions ? "Show nearby vehicles when zoomed in. Positions use stop times, not GPS." : "Show nearby vehicles when zoomed in.",
                          symbol: "bus.fill", color: .rose, isOn: s.liveVehicles)
            SettingToggle(title: "Your route in 3D when tilted",
                          note: "Your walk through stations at its floors’ heights, and rides through tunnels under the land. Off: the tilted map shows the route as the flat map does.",
                          symbol: "cube.transparent.fill", color: .tang, isOn: s.stations3dMap)
            SettingToggle(title: "Buildings in 3D", note: "Buildings stand up when the map is tilted.", symbol: "building.2.fill", isOn: s.buildings3d)
            SettingToggle(title: "Turn the map with two fingers", note: "Twist two fingers to turn the map; pinching only zooms. Off: two fingers never turn it.",
                          symbol: "arrow.trianglehead.clockwise.rotate.90", isOn: s.twoFingerTurn)
        } header: {
            Text("Map and display").id(SettingsPlace.display)
        }
    }

    private var aboutSection: some View {
        Section {
            Button { app.wantsOnboarding = true } label: { SettingLabel(title: "Take a tour", symbol: "play.fill") }.tint(.primary).id(SettingsPlace.about)
            NavigationLink(value: SettingsPlace.privacy) { SettingLabel(title: "Privacy", symbol: "hand.raised.fill") }
            NavigationLink(value: SettingsPlace.credits) { SettingLabel(title: "Walking map credits", symbol: "map.fill", color: .tang) }
        }
    }

    private var resetSection: some View {
        Section {
            Button("Reset all settings", role: .destructive) { confirmReset = true }
                .confirmationDialog(Text("Reset all settings? Your saved places, journeys and search history stay."), isPresented: $confirmReset,
                                    titleVisibility: .visible) {
                    Button("Reset all settings", role: .destructive, action: reset)
                }
        } footer: {
            Text("Your saved places, journeys and search history stay.")
        }
    }

    private func reset() {
        var fresh = Settings()
        fresh.language = store.settings.language // (a choice of its own)
        withAnimation { store.settings = fresh }
        fares.setHalfFare(false)
        if fares.hasDummy { fares.setDummy(false) } // developer mode goes off, and its dummy trips with it (settings.ts)
        pace.forget()
        AppClock.shared.stop()
    }

    private func developerSection(_ s: Binding<Settings>) -> some View {
        Section {
            SettingToggle(title: "Developer mode", note: "Show diagnostics and testing tools.", symbol: "hammer.fill", isOn: Binding(get: { s.wrappedValue.devOptions }, set: { on in
                withAnimation { s.wrappedValue.devOptions = on }
                if !on, fares.hasDummy { fares.setDummy(false) }
            }))
            if s.wrappedValue.devOptions {
                NavigationLink(value: SettingsPlace.developer) { SettingLabel(title: "Testing tools", symbol: "testtube.2", color: .rose) }
            }
        }
    }
}

/// Settings › Transport types: what to travel with, at least one.
struct TransportTypesScreen: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        List {
            Section {
                ForEach(TransportMode.allCases) { mode in
                    let on = Set(store.settings.modes ?? TransportMode.allCases)
                    SettingToggle(title: LocalizedStringKey(mode.label), symbol: mode.symbol, color: mode.color,
                                  isOn: Binding(get: { on.contains(mode) }, set: { want in
                                      let next = want ? on.union([mode]) : on.subtracting([mode])
                                      if !next.isEmpty { store.settings.modes = Settings.types(next) }
                                  }))
                        .disabled(on == [mode])
                }
            } footer: {
                Text("Journeys use the types that are on. One of them always stays on.")
            }
        }
        .navigationTitle(Text("Transport types"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

private extension TransportMode {
    var symbol: String {
        switch self {
        case .train: return "train.side.front.car"
        case .tram: return "tram.fill"
        case .bus: return "bus.fill"
        case .ship: return "ferry.fill"
        case .cableway: return "cablecar.fill"
        }
    }

    var color: MapColor {
        switch self {
        case .train, .cableway: return .rose
        case .tram: return .tang
        case .bus: return .navy
        case .ship: return .sun
        }
    }
}

/// Where the walking map comes from.
struct CreditsScreen: View {
    var body: some View {
        List {
            Section {
                Text("Walking routes follow paths from © OpenStreetMap contributors (ODbL); building entrances also from swisstopo (Amtliches Gebäudeadressverzeichnis).")
                Link("OpenStreetMap copyright", destination: URL(string: "https://www.openstreetmap.org/copyright")!)
            }
        }
        .navigationTitle(Text("Walking map credits"))
        .navigationBarTitleDisplayMode(.inline)
    }
}
