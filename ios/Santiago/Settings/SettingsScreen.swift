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

/// The Settings page: personal preferences, walking and accessibility, walking speed, transport types, map and display,
/// and the way into Language and Add-ons. Everything is saved on this device (src/settings.ts).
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
    @State private var devKmh = 5.0
    @State private var devResult = ""

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            List {
                if let notice = pace.data.notice { paceNotice(notice) }
                topSection
                personalSection($store.settings)
                accessSection($store.settings)
                speedSection($store.settings)
                modesSection($store.settings)
                displaySection($store.settings)
                resetSection
                developerSection($store.settings)
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            // screens of the sheet reached from here (an event of the Events add-on, …)
            .navigationDestination(for: SheetRoute.self) { SheetDestination(route: $0) }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: Sections

    private var topSection: some View {
        Section {
            NavigationLink { LanguageScreen() } label: {
                HStack {
                    SettingLabel(title: "Language", symbol: "globe", color: .navy)
                    Spacer()
                    Text(AppLanguage.of(store.settings.language)?.nativeName ?? store.t("Device language"))
                        .foregroundStyle(.secondary)
                }
            }
            NavigationLink { AddonsScreen() } label: {
                HStack {
                    SettingLabel(title: "Add-ons", symbol: "puzzlepiece.extension.fill", color: .rose)
                    Spacer()
                    Text(addons.enabledCount > 0 ? "\(addons.enabledCount) on" : store.t("None")).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func personalSection(_ s: Binding<Settings>) -> some View {
        Section {
            SettingToggle(title: "Half Fare Travelcard", note: "Show reduced prices on journeys.", symbol: "creditcard.fill", color: .navy,
                          isOn: Binding(get: { fares.profile.hasHalfFare == true }, set: { fares.setHalfFare($0) }))
            SettingToggle(title: "New to Switzerland", note: "Migration offices first in the search, and language courses with the Events add-on.",
                          symbol: "globe.europe.africa.fill", color: .navy, isOn: s.newcomer)
            NavigationLink { SavedPlacesScreen() } label: {
                HStack {
                    SettingLabel(title: "Saved places", note: "Home, work and starred places.", symbol: "star.fill", color: .sun)
                    Spacer()
                    if search.saved.count > 0 { Text("\(search.saved.count)").foregroundStyle(.secondary).monospacedDigit() }
                }
            }
            SettingToggle(title: "Remember searches", note: "Keep recent places and trips on this device until cleared.",
                          symbol: "clock.arrow.circlepath", color: .navy, isOn: Binding(get: { s.wrappedValue.searchHistory }, set: {
                              s.wrappedValue.searchHistory = $0
                              historyCleared = false
                          }))
            Button("Clear search history", role: .destructive) { confirmClearHistory = true }
                .confirmationDialog("Clear your recent and frequent searches on this device? Your saved places stay.",
                                    isPresented: $confirmClearHistory, titleVisibility: .visible) {
                    Button("Clear search history", role: .destructive) {
                        search.history.clear() // recent and frequent searches; saved places stay
                        historyCleared = true
                    }
                }
        } header: {
            Text("Personal preferences")
        } footer: {
            if historyCleared { Text("Search history cleared.") }
        }
    }

    private func accessSection(_ s: Binding<Settings>) -> some View {
        Section {
            Picker(selection: Binding(get: { AccessChoice(s.wrappedValue) }, set: { $0.apply(to: &s.wrappedValue) })) {
                ForEach(AccessChoice.allCases) { Text($0.label).tag($0) }
            } label: { SettingLabel(title: "Stairs and access", symbol: "figure.roll", color: .navy) }
            Picker(selection: Binding(get: { HillChoice(s.wrappedValue) }, set: { $0.apply(to: &s.wrappedValue) })) {
                ForEach(HillChoice.allCases) { Text($0.label).tag($0) }
            } label: { SettingLabel(title: "Hills", symbol: "mountain.2.fill", color: .rose) }
            Stepper(value: s.extraChangeMin, in: 0...15) {
                SettingLabel(title: "Extra change time", symbol: "arrow.left.arrow.right", color: .tang)
                    .overlay(alignment: .trailing) { Text("\(s.wrappedValue.extraChangeMin) min").foregroundStyle(.secondary).offset(x: -4) }
            }
            .accessibilityValue("\(s.wrappedValue.extraChangeMin) min")
            Stepper(value: s.maxWalkMin, in: 5...60, step: 5) {
                SettingLabel(title: "Maximum walk", symbol: "figure.walk", color: .sun)
                    .overlay(alignment: .trailing) { Text("\(s.wrappedValue.maxWalkMin) min").foregroundStyle(.secondary).offset(x: -4) }
            }
            .accessibilityValue("\(s.wrappedValue.maxWalkMin) min")
        } header: {
            Text("Walking and accessibility")
        } footer: {
            if s.wrappedValue.effective.stepFree { Text("Step-free boarding and paths can’t be guaranteed. Check with the operator.") }
        }
    }

    private func speedSection(_ s: Binding<Settings>) -> some View {
        Section {
            SpeedSlider(kmh: Binding(get: { s.wrappedValue.walkKmh }, set: { v in
                s.wrappedValue.walkKmh = v
                pace.forget() // you set the speed yourself: measure afresh from here
            }))
            SettingToggle(title: "Adjust to how I walk", note: "Use my measured pace.", symbol: "figure.walk.motion", color: .navy,
                          isOn: Binding(get: { s.wrappedValue.autoSpeed }, set: {
                              s.wrappedValue.autoSpeed = $0
                              if !$0 { pace.forget() } // switched off: delete what was measured
                          }))
        } header: {
            Text("Walking speed")
        } footer: {
            Text("Pace stays on this device and is deleted when switched off.")
        }
    }

    private func modesSection(_ s: Binding<Settings>) -> some View {
        Section("Transport types") {
            ForEach(TransportMode.allCases) { mode in
                let on = Set(s.wrappedValue.modes ?? TransportMode.allCases)
                SettingToggle(title: Self.modeTitle(mode), symbol: Self.modeSymbol(mode), color: Self.modeColor(mode),
                              isOn: Binding(get: { on.contains(mode) }, set: { want in
                                  var next = on
                                  if want { next.insert(mode) } else { next.remove(mode) }
                                  guard !next.isEmpty else { return } // keep at least one
                                  s.wrappedValue.modes = next.count == TransportMode.allCases.count ? nil : TransportMode.allCases.filter(next.contains)
                              }))
                .disabled(on.contains(mode) && on.count == 1)
            }
        }
    }

    private func displaySection(_ s: Binding<Settings>) -> some View {
        Section("Map and display") {
            Picker(selection: s.appearance) {
                Text("System").tag("system")
                Text("Light").tag("light")
                Text("Dark").tag("dark")
            } label: { SettingLabel(title: "Appearance", symbol: "circle.lefthalf.filled", color: .navy) }
            SettingToggle(title: "Live vehicles", note: "Show nearby vehicles when zoomed in.", symbol: "bus.fill", color: .navy, isOn: s.liveVehicles)
            SettingToggle(title: "3D stations when tilted",
                          note: "Train stations as outlines, outside and in, and your walk at its floors. Off: the tilted map shows the route as the flat map does.",
                          symbol: "cube.transparent", color: .navy, isOn: s.stations3dMap)
            SettingToggle(title: "First-person walk-through", note: "The 3D station view offers a walk-through from your eye level.",
                          symbol: "eye.fill", color: .navy, isOn: s.firstPerson)
        }
    }

    private var resetSection: some View {
        Section {
            Button("Reset all settings", role: .destructive) { confirmReset = true }
                .confirmationDialog("Reset all settings to how they were at the start?", isPresented: $confirmReset, titleVisibility: .visible) {
                    Button("Reset all settings", role: .destructive) {
                        store.settings = Settings()
                        fares.setHalfFare(false)
                        if fares.hasDummy { fares.setDummy(false) } // developer mode goes off with its dummy trips (settings.ts)
                        pace.forget()
                    }
                }
            Button("Show the introduction again") { app.wantsOnboarding = true }
        } footer: {
            Text("Your saved places and search history stay.")
        }
    }

    @ViewBuilder
    private func developerSection(_ s: Binding<Settings>) -> some View {
        Section {
            SettingToggle(title: "Developer mode", note: "Show diagnostics and testing tools.", symbol: "hammer.fill", color: .navy, isOn: s.devOptions)
        }
        if s.wrappedValue.devOptions {
            Section {
                let sum = pace.summary
                Text(PaceDecision.state(on: s.wrappedValue.autoSpeed, seconds: sum.seconds, stretches: sum.stretches, usual: sum.usualKmh,
                                    current: s.wrappedValue.walkKmh))
                    .font(.footnote)
                VStack(alignment: .leading) {
                    HStack { Text("Simulated walking speed"); Spacer(); Text(String(format: "%.1f km/h", devKmh)).foregroundStyle(.secondary) }
                    Slider(value: $devKmh, in: 2...8, step: 0.1)
                }
                Button("Log a 10-minute walk") {
                    s.wrappedValue.autoSpeed = true
                    pace.logDevWalk(kmh: devKmh)
                    if let to = pace.check(current: s.wrappedValue.walkKmh) {
                        s.wrappedValue.walkKmh = to
                        devResult = "Walking speed changed to \(Settings.nearestPreset(to).label)."
                    } else {
                        devResult = "The speed in use fits already."
                    }
                }
                Button("Delete recorded walks", role: .destructive) { pace.forget(); devResult = "" }
            } header: {
                Text("Test: adjust to how I walk")
            } footer: {
                Text(devResult.isEmpty ? "Walks logged here are instant, at the speed set here. They replace what was recorded and turn “Adjust to how I walk” on." : LocalizedStringKey(devResult))
            }
        }
    }

    // MARK: The notice

    private func paceNotice(_ n: PaceData.Notice) -> some View {
        Section {
            HStack(alignment: .top, spacing: 12) {
                SettingIcon(symbol: "figure.walk.motion", color: .navy)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Walking speed set to \(store.t(Settings.nearestPreset(n.to).label))").font(.headline)
                    Text("Was \(store.t(Settings.nearestPreset(n.from).label)). Based on how you walk.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                Button { pace.closeNotice() } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close")
            }
        }
    }

    // MARK: Words

    private static func modeTitle(_ m: TransportMode) -> LocalizedStringKey {
        switch m {
        case .train: return "Train"
        case .tram: return "Tram"
        case .bus: return "Bus"
        case .ship: return "Boat"
        case .cableway: return "Cable car and funicular"
        }
    }

    private static func modeSymbol(_ m: TransportMode) -> String {
        switch m {
        case .train: return "train.side.front.car"
        case .tram: return "tram.fill"
        case .bus: return "bus.fill"
        case .ship: return "ferry.fill"
        case .cableway: return "cablecar.fill"
        }
    }

    private static func modeColor(_ m: TransportMode) -> MapColor {
        switch m {
        case .train, .cableway: return .rose
        case .tram: return .tang
        case .bus: return .navy
        case .ship: return .sun
        }
    }
}
