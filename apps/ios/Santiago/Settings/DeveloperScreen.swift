#if DEBUG
    import CoreLocation
    import SwiftUI

    /// Settings › Testing tools, with developer mode on: the measured walking pace without a walk, the app at another time, and
    /// fare suggestions without trips. What the tools report stays in English. Not in the App Store's build.
    struct DeveloperScreen: View {
        @Environment(SettingsStore.self) private var store
        @Environment(WalkPace.self) private var pace
        @Environment(FareStore.self) private var fares

        @AppStorage("santiago.walkpace.dev-kmh") private var kmh = 5.0
        @State private var result = ""
        @State private var confirmDelete = false
        @State private var date = AppClock.now
        @State private var running = AppClock.shared.isSimulated

        var body: some View {
            GroupedList {
                paceSection
                clockSection
                Section {
                    SettingToggle(
                        title: "Dummy trips",
                        note: "Fill trip history with four weeks of Bern ↔ Zürich commutes. Turning it off removes them; your own trips stay.",
                        isOn: Binding(get: { fares.hasDummy }, set: { on in
                            if on { store.settings.fareTracking = true }
                            fares.setDummy(on)
                        })
                    )
                } header: { Text("Test: fare suggestions") }
                Section { NavigationLink { HapticsScreen() } label: { Text(verbatim: "Haptics") } }
            }
            .navigationTitle(Text("Testing tools"))
            .navigationBarTitleDisplayMode(.inline)
            .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in
                running = AppClock.shared.isSimulated
            }
        }

        private var paceSection: some View {
            Section {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Recorded so far")
                    Text(verbatim: PaceDecision.state(
                        on: store.settings.autoSpeed,
                        data: pace.data,
                        current: store.settings.walkKmh
                    ))
                    .font(.footnote).foregroundStyle(.secondary)
                }
                WalkSpeedSlider(kmh: $kmh)
                NavigationLink { DrawWalkScreen(kmh: $kmh, log: log) } label: {
                    Text("Draw a path on the map and walk it")
                }
                Button("Log a 10-minute walk") { result = log(metres: kmh / 3.6 * 600) }
                Button("Run the start-up check now") { check() }
                Button("Show the notice") {
                    pace.showSample(current: store.settings.walkKmh)
                    result = "The notice is showing with sample text; the speed itself was not changed. It stays until it is closed, also after a restart."
                }
                Button("Delete recorded walks", role: .destructive) { confirmDelete = true }
                    .confirmationDialog(
                        Text("Delete the recorded walks? This can’t be undone."),
                        isPresented: $confirmDelete,
                        titleVisibility: .visible
                    ) {
                        Button("Delete recorded walks", role: .destructive) {
                            pace.deleteWalks(); result = "Recorded walks deleted."
                        }
                    }
            } header: {
                Text("Test: adjust to how I walk")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if !result.isEmpty { Text(verbatim: result).foregroundStyle(.primary) }
                    Text(
                        "Walks logged here are instant, at the speed set here. They replace what was recorded, count however short they are, and turn “Adjust to how I walk” on. The app changes the walking speed when it starts, so restart it after logging, or run the start-up check here."
                    )
                }
            }
        }

        private var clockSection: some View {
            Section {
                DatePicker("Date and time", selection: $date)
                    .environment(\.timeZone, SwissTime.zone)
                Button("Run the app at this time") { AppClock.shared.start(at: date) }
                Button("Back to the real time") { AppClock.shared.stop() }.disabled(!running)
            } header: {
                Text("Test: another time")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if running {
                        Text("Running at \(SimulatedTime.text(AppClock.now)) (Swiss time).").foregroundStyle(.primary)
                    }
                    Text(
                        "Swiss time. The app starts again at that moment and the clock runs on from there, until the app is closed: journeys, departures and live vehicles are asked for at that time. The chip on the map ends it."
                    )
                }
            }
        }

        /// Logs a walk and says what comes of it.
        private func log(metres: Double) -> String {
            guard pace.log(metres: metres, kmh: kmh) else { return "Nothing logged: the walk has no length." }
            let turnedOn = !store.settings.autoSpeed, average = PaceDecision.usualKmh(pace.data.walks, dev: true) ?? kmh
            store.settings.autoSpeed = true
            return "Logged \(Int(metres.rounded())) m in \(PaceDecision.span(metres / (kmh / 3.6))): average \(String(format: "%.1f", average)) km/h. "
                + (turnedOn ? "Turned on “Adjust to how I walk”. " : "")
                + PaceDecision.fit(
                    average,
                    current: store.settings.walkKmh,
                    same: ", so nothing changes.",
                    change: "Restart the app and"
                )
        }

        private func check() {
            let current = store.settings.walkKmh, usual = PaceDecision.usualKmh(pace.data.walks, dev: pace.data.dev)
            func name(_ kmh: Double) -> String {
                Settings.nearestPreset(kmh).label
            }
            if !store.settings.autoSpeed {
                result = "Nothing to do: “Adjust to how I walk” is off."
            } else if let usual, let to = pace.check(current: current) {
                store.settings.walkKmh = to
                result = "Changed from \(name(current)) to \(name(to)) (usual pace \(String(format: "%.1f", usual)) km/h). The notice is showing."
            } else if let usual {
                result = "No change: the usual pace of \(String(format: "%.1f", usual)) km/h fits \(name(current)), the speed in use."
            } else {
                result = "No change: too little walking recorded. It needs \(PaceDecision.needs), or a walk logged here."
            }
        }
    }

    private struct WalkSpeedSlider: View {
        @Binding var kmh: Double

        var body: some View {
            VStack(alignment: .leading) {
                LabeledContent("Simulated walking speed") {
                    Text(verbatim: String(format: "%.1f km/h", kmh)).monospacedDigit()
                }
                // (no `step`: its sixty ticks would be a dotted line)
                Slider(value: Binding(get: { kmh }, set: { kmh = ($0 * 10).rounded() / 10 }), in: 2 ... 8) {
                    Text("Simulated walking speed")
                }
                .tint(Palette.accent)
                .accessibilityValue(Text(verbatim: String(format: "%.1f km/h", kmh)))
            }
        }
    }

    /// A path tapped on the map, walked at once: the position goes to its end and the walk is logged.
    struct DrawWalkScreen: View {
        @Binding var kmh: Double
        let log: (Double) -> String
        @Environment(AppModel.self) private var app
        @State private var map = MapModel()
        @State private var drawn = DrawnWalk()
        @State private var points: [CLLocationCoordinate2D] = []
        @State private var result = ""

        private var metres: Double {
            zip(points, points.dropFirst()).reduce(0) { $0 + PaceTracker.distance($1.0, $1.1) }
        }

        private var status: String {
            if !result.isEmpty { return result }
            switch points.count {
            case 0: return "Tap the map where the walk starts."
            case 1: return "Tap again for the next point. Add as many as you like."
            default: return "\(points.count) points, \(Int(metres.rounded())) m: \(PaceDecision.span(metres / (kmh / 3.6))) at \(String(format: "%.1f", kmh)) km/h."
            }
        }

        var body: some View {
            MapCanvas(map: map)
                .ignoresSafeArea()
                .onAppear {
                    guard map.layers.isEmpty else { return }
                    map.add(drawn)
                    map.setCamera(center: app.map.center, zoom: app.map.zoom, duration: 0)
                    map.pickPoint = { points.append($0); result = "" }
                }
                .onChange(of: points.count) { drawn.points = points }
                .safeAreaInset(edge: .bottom) {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(verbatim: status).font(.subheadline)
                        WalkSpeedSlider(kmh: $kmh)
                        HStack {
                            Button("Undo") { points.removeLast(); result = "" }.disabled(points.isEmpty)
                            Button("Clear") { points = []; result = "" }.disabled(points.isEmpty)
                            Spacer()
                            Button("Walk it") {
                                guard let end = points.last else { return }
                                app.location.simulate(end)
                                result = "Arrived. " + log(metres)
                            }
                            .buttonStyle(.borderedProminent).foregroundStyle(Palette.onAccent)
                            .disabled(points.count < 2)
                        }
                        .buttonStyle(.bordered)
                    }
                    .padding(16)
                    .glassEffect(in: .rect(cornerRadius: 26))
                    .padding(12)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { map.insets = UIEdgeInsets(
                        top: 100,
                        left: 0,
                        bottom: $0 + 24,
                        right: 0
                    ) }
                }
                .onChange(of: kmh) { result = "" }
                .navigationTitle(Text("Draw a path"))
                .navigationBarTitleDisplayMode(.inline)
        }
    }

    /// The path tapped so far, on the map.
    @Observable
    private final class DrawnWalk: MapLayer {
        var points: [CLLocationCoordinate2D] = []

        func attach(to surface: MapSurface) {
            surface.observe { [weak self, weak surface] in
                guard let self, let surface else { return }
                surface.setShapes(points.count > 1 ? [MapShape(
                    id: "path",
                    geometry: .line(points),
                    stroke: UIColor(Palette.accent),
                    width: 5
                )] : [])
                surface.setMarkers(points.enumerated().map { i, at in MapMarker(
                    id: "\(i)",
                    coordinate: at,
                    icon: Self.dot(i == 0 || i == self.points.count - 1 ? 16 : 11)
                ) })
            }
        }

        private static func dot(_ size: CGFloat) -> MapIcon {
            MapIcon(key: "path-dot", size: CGSize(width: size, height: size)) { g, r, theme in
                let c = CGPoint(x: r.midX, y: r.midY)
                MapDraw.disc(g, c, r.width / 2, theme.onAccent)
                MapDraw.disc(g, c, r.width / 2 - 2, theme.accent)
            }
        }
    }
#endif
