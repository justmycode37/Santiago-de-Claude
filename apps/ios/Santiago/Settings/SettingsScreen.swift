import SwiftUI

/// The choices of "Stairs and access": one pick sets the four access settings (apps/web/src/settings.ts `accessChoice`).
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

    init(_ s: Settings) {
        self = s.avoidHills ? .avoid : s.ignoreHills ? .ignore : s.flatterChanges ? .changes : .balanced
    }

    func apply(to s: inout Settings) {
        s.avoidHills = self == .avoid
        s.ignoreHills = self == .ignore
        s.flatterChanges = self == .changes
    }
}

/// Where Settings can be opened at (`AppModel.openSettings`): one of its sections, or a page of its own.
enum SettingsPlace: Hashable {
    case access, speed, display, about
    case language, addons, addon(Addon), savedPlaces, transport, privacy, credits, acknowledgement(String), fares,
         tripHistory, travelProfile, events, mapLayers, rideRecording
    #if DEBUG
        case developer
    #endif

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
        case .savedPlaces: SavedPlacesScreen()
        case .transport: TransportTypesScreen()
        case .privacy: PrivacyScreen()
        case .credits: AcknowledgementsScreen()
        case .acknowledgement(let name): if let item = Acknowledgement.named(name) { AcknowledgementScreen(item: item) }
        case .fares: FareSuggestionsScreen()
        case .tripHistory: TripHistoryScreen()
        case .travelProfile: FareProfileScreen()
        case .events: EventsScreen()
        case .mapLayers: MapLayersScreen()
        case .rideRecording: RideRecordingScreen()
        #if DEBUG
            case .developer: DeveloperScreen()
        #endif
        }
    }
}

/// The Settings page, as the iPhone's own: personal preferences, walking and accessibility, walking speed, transport types,
/// map and display, and the way into Language, Add-ons, the saved places and Privacy. Everything is saved on this device
/// (apps/web/src/settings.ts, index.html #settingsPage).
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
    @State private var recordsRides = false

    var body: some View {
        @Bindable var store = store
        NavigationStack(path: $path) {
            ScrollViewReader { scroll in
                GroupedList {
                    topSection
                    personalSection($store.settings)
                    accessSection($store.settings)
                    speedSection($store.settings)
                    travelSection($store.settings)
                    displaySection($store.settings)
                    Section {
                        ForEach(["swisstopo", "OpenStreetMap", "MapLibre Native"], id: \.self) { name in
                            NavigationLink(value: SettingsPlace.acknowledgement(name)) { Text(verbatim: name) }
                        }
                    } header: {
                        Text("Map sources & licences")
                    } footer: {
                        Text("Map and tour film: © swisstopo, © OpenStreetMap contributors.")
                    }
                    aboutSection
                    resetSection
                    #if DEBUG
                        developerSection($store.settings)
                    #endif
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
            .task { recordsRides = await RideRecorder.isOffered() }
            .navigationDestination(for: SettingsPlace.self) { SettingsDestination(place: $0) }
            // screens of the sheet reached from here (an event of the Events add-on, …)
            .navigationDestination(for: SheetRoute.self) { SheetDestination(route: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } }
            }
        }
        .haptic(.open, trigger: path.count) { $1 > $0 }
    }

    // MARK: Sections

    private var topSection: some View {
        Section {
            NavigationLink(value: SettingsPlace.language) {
                SettingValue(
                    title: "Language",
                    value: Text(verbatim: AppText.language.ownName ?? AppText.language.englishName),
                    symbol: "globe"
                )
            }
            NavigationLink(value: SettingsPlace.addons) {
                SettingValue(
                    title: "Add-ons",
                    value: addons.enabledCount > 0 ? Text("\(addons.enabledCount) on") : Text("None"),
                    symbol: "puzzlepiece.extension"
                )
            }
        }
    }

    private func personalSection(_ s: Binding<Settings>) -> some View {
        Section {
            TravelcardPicker(
                card: Binding(get: { fares.profile.travelcard },
                              set: { Haptics.play(.select); fares.setTravelcard($0) }),
                symbol: "creditcard"
            )
            SettingToggle(
                title: "New to Switzerland",
                note: "Migration offices first in the search, and language courses with the Events add-on.",
                symbol: "suitcase",
                isOn: s.newcomer
            )
            NavigationLink(value: SettingsPlace.savedPlaces) {
                SettingLabel(title: "Saved places", symbol: "star")
            }
            SettingToggle(title: "Remember searches", symbol: "clock.arrow.circlepath", isOn: s.searchHistory)
            if search.history.count > 0 {
                Button("Clear search history", role: .destructive) { confirmClearHistory = true }
                    .foregroundStyle(Palette.alert)
                    .confirmationDialog(
                        Text(
                            "Clear your recent and frequent searches on this device? Your saved places and journeys stay."
                        ),
                        isPresented: $confirmClearHistory,
                        titleVisibility: .visible
                    ) {
                        Button("Clear search history", role: .destructive) {
                            withAnimation { search.history.clear(); historyCleared = true }
                            Haptics.play(.success)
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
            Picker(selection: Binding(
                get: { AccessChoice(s.wrappedValue) },
                set: { Haptics.play(.select); $0.apply(to: &s.wrappedValue) }
            )) {
                ForEach(AccessChoice.allCases) { Text($0.label).tag($0) }
            } label: { SettingLabel(title: "Stairs and access", symbol: "figure.roll") }
                .pickerStyle(.navigationLink)
            SettingToggle(title: "Less walking", symbol: "figure.walk", isOn: s.lessWalking)
            SettingToggle(title: "Fewer changes", symbol: "arrow.left.arrow.right", isOn: s.fewerChanges)
            SettingToggle(
                title: "Less time outside",
                note: "Prefer journeys with less walking and waiting outdoors.",
                symbol: "cloud.rain",
                isOn: s.lessOutside
            )
            Picker(selection: Binding(
                get: { HillChoice(s.wrappedValue) },
                set: { Haptics.play(.select); $0.apply(to: &s.wrappedValue) }
            )) {
                ForEach(HillChoice.allCases) { Text($0.label).tag($0) }
            } label: { SettingLabel(title: "Hills", symbol: "mountain.2") }
                .pickerStyle(.navigationLink)
            SettingStepper(
                title: "Extra change time",
                symbol: "arrow.left.arrow.right",
                value: s.extraChangeMin,
                range: Settings.extraChangeRange
            )
            SettingStepper(
                title: "Maximum walk",
                symbol: "figure.walk",
                value: s.maxWalkMin,
                range: Settings.maxWalkRange,
                step: Settings.maxWalkStep
            )
            SettingToggle(
                title: "Vibrate before your stop",
                note: "With the app closed a notification tells you when to get off.",
                symbol: "iphone.radiowaves.left.and.right",
                isOn: s.alightBuzz
            )
            SettingToggle(title: "Trip on the lock screen",
                          note: "While you follow a trip, the Lock Screen shows its next step, and notifications tell you when to get off, if you miss a ride, and if a platform changes or a ride is cancelled.",
                          symbol: "platter.filled.bottom.iphone", isOn: s.tripNotice)
        } header: {
            Text("Walking and accessibility").id(SettingsPlace.access)
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if s.wrappedValue.effective
                    .stepFree { Text("Step-free boarding and paths can’t be guaranteed. Check with the operator.") }
                if s.wrappedValue.devOptions {
                    Text(
                        "Step-free transfers allow at least 7 minutes, wheelchair transfers 10. Walking times use swisstopo terrain data."
                    )
                }
            }
        }
    }

    private func speedSection(_ s: Binding<Settings>) -> some View {
        Section {
            SpeedSlider(kmh: s.walkKmh)
            SettingToggle(title: "Adjust to how I walk", symbol: "figure.walk.motion",
                          isOn: s.autoSpeed)
        } header: {
            Text("Walking speed").id(SettingsPlace.speed)
        } footer: {
            Label { Text("Pace stays on this device and is deleted when switched off.") } icon: {
                Image(systemName: "lock").imageScale(.small)
            }
        }
    }

    private func travelSection(_ s: Binding<Settings>) -> some View {
        Section {
            NavigationLink(value: SettingsPlace.transport) {
                SettingValue(
                    title: "Transport types",
                    value: s.wrappedValue.modes
                        .map { Text("\($0.count) of \(TransportMode.allCases.count)") } ?? Text("All"),
                    symbol: "tram"
                )
            }
        }
    }

    private func displaySection(_ s: Binding<Settings>) -> some View {
        Section {
            let look = s.wrappedValue.appearance
            ChoicePicker(
                selection: Binding(get: { look }, set: { Haptics.play(.select); s.wrappedValue.appearance = $0 }),
                chosen: Text(look == "light" ? "Off" : look == "dark" ? "On" : "Like your device")
            ) {
                Text("Like your device").tag("system")
                Text("Off").tag("light")
                Text("On").tag("dark")
            } title: { SettingLabel(title: "Dark mode", symbol: "circle.lefthalf.filled") }
            SettingToggle(title: "Live vehicles",
                          note: s.wrappedValue
                              .devOptions ? "Show nearby vehicles when zoomed in. Positions use stop times, not GPS." :
                              nil,
                          symbol: "bus", isOn: s.liveVehicles)
            if MapModel.has3D { SettingToggle(title: "Map in 3D", note: note3D, symbol: "view.3d", isOn: s.map3d) }
            SettingToggle(
                title: "Turn the map with two fingers",
                note: "Twist two fingers to turn the map; pinching only zooms. Off: two fingers never turn it.",
                symbol: "arrow.trianglehead.clockwise.rotate.90",
                isOn: s.twoFingerTurn
            )
            SettingToggle(
                title: "Haptic feedback",
                note: "A light tap when you choose or change something. The vibration before your stop has its own switch.",
                symbol: "hand.tap",
                isOn: s.haptics
            )
        } header: {
            Text("Map and display").id(SettingsPlace.display)
        }
    }

    /// (off by itself, it says why)
    private var note3D: LocalizedStringKey {
        switch app.map.fall {
        case .ended: "Off because the app closed unexpectedly while the map was in 3D. You can switch it on again."
        case .slow: "Off because the map did not run smoothly in 3D on this iPhone. You can switch it on again."
        case nil: "Mountains and buildings stand up, and the map lies tilted."
        }
    }

    private var aboutSection: some View {
        Section {
            Button { app.wantsOnboarding = true } label: { SettingLabel(title: "Take a tour", symbol: "play") }
                .tint(.primary).id(SettingsPlace.about)
            NavigationLink(value: SettingsPlace.privacy) { SettingLabel(title: "Privacy", symbol: "hand.raised") }
            NavigationLink(value: SettingsPlace.credits) { SettingLabel(title: "Acknowledgements", symbol: "heart") }
            if AppContact.ours.isReachable, let mail = AppContact.ours.mail {
                Link(destination: mail) { SettingValue(
                    title: "Contact",
                    value: Text(verbatim: AppContact.ours.email),
                    symbol: "envelope"
                ) }.tint(.primary)
            }
            SettingValue(title: "Version", value: Text(verbatim: WorldDiary.app), symbol: "info.circle")
            let diary = MapModel.has3D ? WorldDiary.last()?.line : nil
            if let diary { DiaryRow(line: diary) }
            if CrashShelf.own.hasReport { CrashRow(map: diary) }
            if recordsRides {
                NavigationLink(value: SettingsPlace.rideRecording) {
                    SettingLabel(title: "Ride recording", symbol: "record.circle")
                }
            }
        }
    }

    private var resetSection: some View {
        Section {
            Button("Reset all settings", role: .destructive) { confirmReset = true }.foregroundStyle(Palette.alert)
                .confirmationDialog(
                    Text("Reset all settings? Your saved places, journeys and search history stay."),
                    isPresented: $confirmReset,
                    titleVisibility: .visible
                ) {
                    Button("Reset all settings", role: .destructive, action: reset)
                }
        }
    }

    private func reset() {
        Haptics.play(.success)
        var fresh = Settings()
        fresh.language = store.settings.language // (a choice of its own)
        withAnimation { store.settings = fresh }
        fares.setTravelcard(nil)
        if fares
            .hasDummy { fares.setDummy(false) } // developer mode goes off, and its dummy trips with it (settings.ts)
        pace.forget()
        UserDefaults.standard.removeObject(forKey: JourneyTimeSheet.arriveByKey) // (the web's trip-ends.ts, `resets`)
        AppClock.shared.stop()
    }

    #if DEBUG
        private func developerSection(_ s: Binding<Settings>) -> some View {
            Section {
                SettingToggle(
                    title: "Developer mode",
                    symbol: "hammer",
                    isOn: Binding(get: { s.wrappedValue.devOptions }, set: { on in
                        withAnimation { s.wrappedValue.devOptions = on }
                        guard !on else { return }
                        if fares.hasDummy { fares.setDummy(false) }
                        AppClock.shared.stop()
                    })
                )
                if s.wrappedValue.devOptions {
                    NavigationLink(value: SettingsPlace.developer) { SettingLabel(
                        title: "Testing tools",
                        symbol: "testtube.2"
                    ) }
                }
            }
        }
    #endif
}

/// Settings › Transport types: what to travel with, at least one.
struct TransportTypesScreen: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        GroupedList {
            Section {
                ForEach(TransportMode.allCases) { mode in
                    let on = Set(store.settings.modes ?? TransportMode.allCases)
                    SettingToggle(title: LocalizedStringKey(mode.label), symbol: mode.symbol,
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
        case .tram: return "tram"
        case .bus: return "bus"
        case .ship: return "ferry"
        case .cableway: return "cablecar"
        }
    }
}
