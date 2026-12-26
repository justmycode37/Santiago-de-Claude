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
    case saved, access, speed, transport, display, about
    case language, addons, addon(Addon), privacy, credits, acknowledgement(String), events
    #if DEBUG
    case developer, drawWalk, haptics
    #endif

    var isSection: Bool {
        switch self {
        case .saved, .access, .speed, .transport, .display, .about: return true
        #if DEBUG
        case .developer: return true
        #endif
        default: return false
        }
    }
}

/// The page behind a row of Settings.
struct SettingsDestination: View {
    let place: SettingsPlace

    var body: some View {
        switch place {
        case .saved, .access, .speed, .transport, .display, .about: EmptyView() // (sections of the first page)
        case .language: LanguageScreen()
        case .addons: AddonsScreen()
        case .addon(let addon): AddonsScreen(first: addon)
        case .privacy: PrivacyScreen()
        case .credits: AcknowledgementsScreen()
        case .acknowledgement(let name): if let item = Acknowledgement.named(name) { AcknowledgementScreen(item: item) }
        case .events: EventsScreen()
        #if DEBUG
        case .developer: EmptyView()
        case .drawWalk: DrawWalkScreen()
        case .haptics: HapticsScreen()
        #endif
        }
    }
}

/// The Settings page (src/settings.ts, index.html #settingsPage): the web's groups in the web's order. What only this app has stands at the end
/// of a group, or in one of its own between "Reset all settings" and developer mode. Everything is saved on this device.
struct SettingsScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var store
    @Environment(Addons.self) private var addons
    @Environment(FareStore.self) private var fares
    @Environment(WalkPace.self) private var pace
    @Environment(SearchStore.self) private var search
    @Environment(\.openURL) private var openURL

    @State private var confirmReset = false
    @State private var confirmClearHistory = false
    @State private var historyCleared = false
    @State private var path = NavigationPath()
    /// Its groups have their places: it can be scrolled to one.
    @State private var isLaid = false

    var body: some View {
        @Bindable var store = store
        NavigationStack(path: $path) {
            ScrollViewReader { scroll in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        top
                        personal($store.settings)
                        SavedPlacesGroup()
                        access($store.settings)
                        speed($store.settings)
                        transport
                        display($store.settings)
                        tour
                        resetting
                        about
                        #if DEBUG
                        developer($store.settings)
                        #endif
                    }
                    .padding(EdgeInsets(top: 8, leading: 16, bottom: 40, trailing: 16))
                    .onGeometryChange(for: Bool.self) { $0.size.height > 0 } action: { isLaid = $0 }
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .safeAreaInset(edge: .top, spacing: 0) { head }
                // (also while it is open: the notice about the walking speed leads to that)
                .onChange(of: app.settingsPlace, initial: true) { go(scroll) }
                .onChange(of: isLaid) { go(scroll) }
            }
            .background(Palette.spBg.ignoresSafeArea())
            .navigationTitle(Text("Settings"))
            .toolbar(.hidden, for: .navigationBar)
            .swipesBack()
            .navigationDestination(for: SettingsPlace.self) { SettingsDestination(place: $0) }
            // screens of the sheet reached from here (an event of the Events add-on, …)
            .navigationDestination(for: SheetRoute.self) { SheetDestination(route: $0) }
        }
        .haptic(.open, trigger: path.count) { $1 > $0 }
    }

    /// Stays at the top while the page scrolls (`.set-top`).
    private var head: some View {
        HStack(spacing: 12) {
            Text("Settings").type(34, 700, line: 37.4, tracking: 0.34).foregroundStyle(Palette.barText).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            PageClose(label: "Close settings") { app.showSettings = false }
        }
        .frame(minHeight: 52)
        .padding(EdgeInsets(top: 10, leading: 16, bottom: 0, trailing: 16))
        .background(Palette.spBg.ignoresSafeArea())
    }

    /// To where it was opened at.
    private func go(_ scroll: ScrollViewProxy) {
        guard let place = app.settingsPlace, !place.isSection || isLaid else { return }
        app.settingsPlace = nil
        guard place.isSection else { return path = NavigationPath([place]) }
        path = NavigationPath()
        scroll.scrollTo(place, anchor: .top)
    }

    // MARK: Groups

    private var top: some View {
        SetGroup {
            leads(to: .language, WebIcon.Settings.language, Text("Language"), value: Text(verbatim: AppText.language.ownName ?? AppText.language.englishName))
            leads(to: .addons, WebIcon.Settings.addOns, Text("Add-ons"), value: addons.enabledCount > 0 ? Text("\(addons.enabledCount) on") : Text("None"))
        }
    }

    private func leads(to place: SettingsPlace, _ icon: WebIcon, _ title: Text, value: Text? = nil) -> some View {
        Button { path.append(place) } label: { SetNav(icon, title, value: value) }.buttonStyle(.setRow)
    }

    @ViewBuilder private func personal(_ s: Binding<Settings>) -> some View {
        SetHead("Personal preferences")
        SetGroup {
            SetSwitch(WebIcon.Settings.halfFareTravelcard, Text("Half Fare Travelcard"), note: Text("Show reduced prices on journeys."),
                      isOn: Binding(get: { fares.profile.hasHalfFare == true }, set: { fares.setHalfFare($0) }))
            SetSwitch(WebIcon.Settings.newToSwitzerland, Text("New to Switzerland"),
                      note: Text("Migration offices first in the search, and language courses with the Events add-on."), isOn: s.newcomer)
            SetSwitch(WebIcon.Settings.rememberSearches, Text("Remember searches"), note: Text("Keep recent places and trips on this device until cleared."),
                      isOn: s.searchHistory)
            if search.history.count > 0 {
                SetAction("Clear search history") { confirmClearHistory = true }
                    .alert(Text("Clear your recent and frequent searches on this device? Your saved places and journeys stay."), isPresented: $confirmClearHistory) {
                        Button("Clear search history", role: .destructive) {
                            search.history.clear()
                            historyCleared = true
                            Haptics.play(.success)
                            AccessibilityNotification.Announcement(String(localized: "Search history cleared.")).post()
                        }
                        Button("Cancel", role: .cancel) {}
                    }
            }
        }
        .onChange(of: s.wrappedValue.searchHistory) { historyCleared = false }
        if historyCleared, search.history.count == 0 { SetFoot("Search history cleared.") }
    }

    @ViewBuilder private func access(_ s: Binding<Settings>) -> some View {
        SetHead("Walking and accessibility").opens(.access)
        SetGroup {
            SetChoice(WebIcon.Settings.stairsAndAccess, Text("Stairs and access"),
                      value: Binding(get: { AccessChoice(s.wrappedValue) }, set: { $0.apply(to: &s.wrappedValue) }), choices: AccessChoice.allCases.map { ($0, Text($0.label)) })
            SetSwitch(WebIcon.Settings.lessTimeOutside, Text("Less time outside"), note: Text("Prefer journeys with less walking and waiting outdoors."), isOn: s.lessOutside)
            SetChoice(WebIcon.Settings.hills, Text("Hills"),
                      value: Binding(get: { HillChoice(s.wrappedValue) }, set: { $0.apply(to: &s.wrappedValue) }), choices: HillChoice.allCases.map { ($0, Text($0.label)) })
            SetRow(WebIcon.Settings.extraChangeTime, Text("Extra change time"), note: minutes(s.wrappedValue.extraChangeMin)) {
                SetStepper(less: "Less extra change time", more: "More extra change time", value: s.extraChangeMin, range: Settings.extraChangeRange)
            }
            SetRow(WebIcon.Settings.maximumWalk, Text("Maximum walk"), note: minutes(s.wrappedValue.maxWalkMin)) {
                SetStepper(less: "Shorter maximum walk", more: "Longer maximum walk", value: s.maxWalkMin, range: Settings.maxWalkRange, step: Settings.maxWalkStep)
            }
            SetSwitch(WebIcon.Settings.vibrateBeforeYourStop, Text("Vibrate before your stop"), note: Text("With the app closed a notification tells you when to get off."),
                      isOn: s.alightBuzz)
            SetSwitch(WebIcon.Settings.tripOnTheLockScreen, Text("Trip on the lock screen"),
                      note: Text("While you follow a trip, the Lock Screen shows its next step, and notifications tell you when to get off, if you miss a ride, and if a platform changes or a ride is cancelled."),
                      isOn: s.tripNotice)
        }
        if s.wrappedValue.effective.stepFree { SetFoot("Step-free boarding and paths can’t be guaranteed. Check with the operator.") }
        if s.wrappedValue.devOptions { SetFoot("Step-free transfers allow at least 7 minutes, wheelchair transfers 10. Walking times use swisstopo terrain data.") }
    }

    private func minutes(_ n: Int) -> Text { Text(verbatim: SwissTime.minutes(n)) }

    @ViewBuilder private func speed(_ s: Binding<Settings>) -> some View {
        SetHead("Walking speed").opens(.speed)
        SetGroup {
            SpeedSlider(kmh: s.walkKmh).padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            SetSwitch(WebIcon.Settings.adjustToHowIWalk, Text("Adjust to how I walk"), note: Text("Use my measured pace."), isOn: s.autoSpeed).setLine()
        }
        SetDetails(foot: "Walking map credits") {
            SetFoot("Walking routes follow paths from © [OpenStreetMap](https://www.openstreetmap.org/copyright) contributors (ODbL); building entrances also from swisstopo (Amtliches Gebäudeadressverzeichnis).")
        }
        SetPrivate("Pace stays on this device and is deleted when switched off.")
    }

    /// At least one of them stays on.
    @ViewBuilder private var transport: some View {
        let on = Set(store.settings.modes ?? TransportMode.allCases)
        SetHead("Transport types").opens(.transport)
        SetGroup {
            ForEach(TransportMode.allCases) { mode in
                SetSwitch(mode.settingIcon, Text(LocalizedStringKey(mode.label)), isOn: Binding(get: { on.contains(mode) }, set: { want in
                    let next = want ? on.union([mode]) : on.subtracting([mode])
                    if !next.isEmpty { store.settings.modes = Settings.types(next) }
                }))
                .disabled(on == [mode])
            }
        }
    }

    @ViewBuilder private func display(_ s: Binding<Settings>) -> some View {
        SetHead("Map and display").opens(.display)
        SetGroup {
            SetChoice(WebIcon.Settings.darkMode, Text("Dark mode"), value: s.appearance,
                      choices: [("system", Text("Like your device")), ("light", Text("Off")), ("dark", Text("On"))])
            SetSwitch(WebIcon.Settings.liveVehicles, Text("Live vehicles"),
                      note: Text(s.wrappedValue.devOptions ? "Show nearby vehicles when zoomed in. Positions use stop times, not GPS." : "Show nearby vehicles when zoomed in."), isOn: s.liveVehicles)
            SetSwitch(WebIcon.Settings.yourRouteIn3DWhenTilted, Text("Your route in 3D when tilted"),
                      note: Text("Your walk through stations at its floors' heights, and rides through tunnels under the land. Off: the tilted map shows the route as the flat map does."),
                      isOn: s.stations3dMap)
            SetSwitch(WebIcon.Settings.buildingsIn3D, Text("Buildings in 3D"),
                      note: Text("Every building with its real roof when the map is tilted (swisstopo). Loads less with the data saver on, and while the map follows a ride: about 1.5 MB a km in a city."),
                      isOn: s.buildings3d)
            // (the app's own: the map in 3D went off by itself, and this alone brings it back)
            if let fall = app.map.fall {
                SetSwitch(WebIcon.K.cube.on(Palette.navy), Text("Map in 3D"), note: note(of: fall), isOn: Binding { false } set: { _ in app.map.allow3D() })
            }
            SetSwitch(WebIcon.Settings.turnTheMapWithTwoFingers, Text("Turn the map with two fingers"),
                      note: Text("Twist two fingers to turn the map; pinching only zooms. Off: two fingers never turn it."), isOn: s.twoFingerTurn)
            SetSwitch(WebIcon.Settings.experimentalAlternativeSettings, Text("Experimental alternative settings"),
                      note: Text("Drag across the bar to preview Satellite, Maps or Settings. Tap the pin to see layers, or hold it and slide up to choose one."),
                      isOn: s.alternativeSettings)
            SetSwitch(WebIcon.Settings.vibrateBeforeYourStop.on(Palette.navy), Text("Haptic feedback"),
                      note: Text("A light tap when you choose or change something. The vibration before your stop has its own switch."), isOn: s.haptics)
        }
    }

    private func note(of fall: WorldDiary.Fall) -> Text {
        switch fall {
        case .ended: Text("Off because the app closed unexpectedly while the map was in 3D. You can switch it on again.")
        case .slow: Text("Off because the map did not run smoothly in 3D on this iPhone. You can switch it on again.")
        }
    }

    private var tour: some View {
        SetGroup { SetAction("Take a tour") { app.showSettings = false; app.showOnboarding = true } }.padding(.top, 32)
    }

    @ViewBuilder private var resetting: some View {
        SetGroup {
            SetAction("Reset all settings") { confirmReset = true }
                .alert(Text("Reset all settings? Your saved places, journeys and search history stay."), isPresented: $confirmReset) {
                    Button("Reset all settings", role: .destructive, action: reset)
                    Button("Cancel", role: .cancel) {}
                }
        }
        .padding(.top, 32)
        SetFoot("Your saved places, journeys and search history stay.")
    }

    /// Of this app alone.
    private var about: some View {
        SetGroup {
            leads(to: .privacy, WebIcon.Glyph.shield.on(Palette.navy), Text("Privacy"))
            leads(to: .credits, WebIcon.Glyph.heart.on(Palette.rose), Text("Acknowledgements"))
            if AppContact.ours.isReachable, let mail = AppContact.ours.mail {
                Button { openURL(mail) } label: { SetNav(WebIcon.Glyph.mail.on(Palette.navy), Text("Contact"), value: Text(verbatim: AppContact.ours.email)) }.buttonStyle(.setRow)
            }
            SetRow(WebIcon.Glyph.info.on(Palette.navy), Text("Version")) { SetValue(Text(verbatim: WorldDiary.app)) }.accessibilityElement(children: .combine)
            if MapModel.has3D, let diary = WorldDiary.last() { DiaryRow(line: diary.line) }
        }
        .padding(.top, 32)
        .opens(.about, above: 24)
    }

    private func reset() {
        Haptics.play(.success)
        var fresh = Settings()
        fresh.language = store.settings.language // (a choice of its own)
        store.settings = fresh
        fares.setHalfFare(false)
        if fares.hasDummy { fares.setDummy(false) } // developer mode goes off, and its dummy trips with it (settings.ts)
        pace.forget()
        UserDefaults.standard.removeObject(forKey: JourneyTimeSheet.arriveByKey) // (the web's trip-ends.ts, `resets`)
        AppClock.shared.stop()
    }

    #if DEBUG
    @ViewBuilder private func developer(_ s: Binding<Settings>) -> some View {
        SetGroup {
            SetSwitch(WebIcon.Settings.developerMode, Text("Developer mode"), note: Text("Show diagnostics and testing tools."), isOn: Binding(get: { s.wrappedValue.devOptions }, set: { on in
                s.wrappedValue.devOptions = on
                guard !on else { return }
                if fares.hasDummy { fares.setDummy(false) }
                AppClock.shared.stop()
            }))
        }
        .padding(.top, 32)
        .opens(.developer, above: 24)
        if s.wrappedValue.devOptions { DeveloperTools { path.append($0) } }
    }
    #endif
}

extension View {
    /// Where `AppModel.openSettings(at:)` scrolls to: 8 pt above the words of the head.
    func opens(_ place: SettingsPlace, above: CGFloat = 20) -> some View {
        overlay(alignment: .top) { Color.clear.frame(height: 1).id(place).padding(.top, above).accessibilityHidden(true) }
    }
}

private extension TransportMode {
    var settingIcon: WebIcon {
        switch self {
        case .train: WebIcon.Settings.train
        case .tram: WebIcon.Settings.tram
        case .bus: WebIcon.Settings.bus
        case .ship: WebIcon.Settings.boat
        case .cableway: WebIcon.Settings.cableCarAndFunicular
        }
    }
}
