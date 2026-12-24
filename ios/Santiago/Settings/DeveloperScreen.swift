#if DEBUG
import CoreLocation
import SwiftUI

/// The testing tools under the switch of developer mode (index.html `#devTools`): the measured walking pace without a walk, the app at another
/// time, fare suggestions without trips. What the tools report stays in English. Not in the App Store's build.
struct DeveloperTools: View {
    let open: (SettingsPlace) -> Void
    @Environment(SettingsStore.self) private var store
    @Environment(WalkPace.self) private var pace
    @Environment(FareStore.self) private var fares

    @AppStorage(WalkSpeedSlider.key) private var kmh = 5.0
    @State private var result = ""
    @State private var confirmDelete = false
    @State private var date = AppClock.now
    @State private var running = AppClock.shared.isSimulated

    var body: some View {
        SetHead("Test: adjust to how I walk")
        SetGroup {
            SetRow(nil, Text("Recorded so far"), note: Text(verbatim: PaceDecision.state(on: store.settings.autoSpeed, data: pace.data, current: store.settings.walkKmh)))
                .accessibilityElement(children: .combine)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Text("Simulated walking speed").foregroundStyle(Palette.barText)
                    Spacer(minLength: 0)
                    Text(verbatim: WalkSpeedSlider.text(kmh)).monospacedDigit().foregroundStyle(Palette.barSecondary)
                }
                .type(17, line: 21.25)
                .accessibilityHidden(true)
                WalkSpeedSlider(kmh: $kmh)
            }
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .setLine()
            SetAction("Draw a path on the map and walk it", hasLine: true) { open(.drawWalk) }
            SetAction("Log a 10-minute walk", hasLine: true) { result = pace.logWalk(metres: kmh / 3.6 * 600, kmh: kmh, store) }
            SetAction("Run the start-up check now", hasLine: true) { check() }
            SetAction("Show the notice", hasLine: true) {
                pace.showSample(current: store.settings.walkKmh)
                result = "The notice is showing with sample text; the speed itself was not changed. It stays until it is closed, also after a restart."
            }
            SetAction("Delete recorded walks", hasLine: true) { confirmDelete = true }
                .alert(Text("Delete the recorded walks? This can’t be undone."), isPresented: $confirmDelete) {
                    Button("Delete recorded walks", role: .destructive) { pace.deleteWalks(); result = "Recorded walks deleted." }
                    Button("Cancel", role: .cancel) {}
                }
        }
        said(result)
        SetFoot("Walks logged here are instant, at the speed set here. They replace what was recorded, count however short they are, and turn “Adjust to how I walk” on. The app changes the walking speed when it starts, so restart it after logging, or run the start-up check here.")

        SetHead("Test: another time")
        SetGroup {
            HStack(spacing: 12) {
                field("Date", .date)
                field("Time", .hourAndMinute)
            }
            .environment(\.timeZone, SwissTime.zone)
            .padding(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            SetAction("Run the app at this time", hasLine: true) { AppClock.shared.start(at: date) }
            SetAction("Back to the real time", hasLine: true) { AppClock.shared.stop() }.disabled(!running)
        }
        .onReceive(NotificationCenter.default.publisher(for: AppClock.changed)) { _ in running = AppClock.shared.isSimulated }
        if running { said("Running at \(SimulatedTime.text(AppClock.now)) (Swiss time).") }
        SetFoot("Swiss time. The app starts again at that moment and the clock runs on from there, until the app is closed: journeys, departures and live vehicles are asked for at that time. The chip on the map ends it.")

        SetHead("Test: fare suggestions")
        SetGroup {
            SetSwitch(nil, Text("Dummy trips"), note: Text("Fill trip history with four weeks of Bern ↔ Zürich commutes. Turning it off removes them; your own trips stay."),
                      isOn: Binding(get: { fares.hasDummy }, set: { on in
                          if on { store.settings.fareTracking = true }
                          fares.setDummy(on)
                      }))
            Button { open(.haptics) } label: { SetRow(nil, Text(verbatim: "Haptics")) { SetChevron() } }.buttonStyle(.setRow)
        }
    }

    /// What a tool has done (`.dev-result`).
    @ViewBuilder private func said(_ text: String) -> some View {
        if !text.isEmpty {
            Text(verbatim: text).type(13, line: 18.2).foregroundStyle(Palette.barText).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(EdgeInsets(top: 8, leading: 16, bottom: 0, trailing: 16))
        }
    }

    private func field(_ title: LocalizedStringKey, _ part: DatePickerComponents) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).type(15).foregroundStyle(Palette.barSecondary).accessibilityHidden(true)
            DatePicker(title, selection: $date, displayedComponents: part).labelsHidden()
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(Palette.spFill, in: RoundedRectangle(cornerRadius: 10, style: .circular))
        }
    }

    private func check() {
        let current = store.settings.walkKmh, usual = PaceDecision.usualKmh(pace.data.walks, dev: pace.data.dev)
        func name(_ kmh: Double) -> String { Settings.nearestPreset(kmh).label }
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

private extension WalkPace {
    /// Logs a walk and says what comes of it.
    func logWalk(metres: Double, kmh: Double, _ store: SettingsStore) -> String {
        guard log(metres: metres, kmh: kmh) else { return "Nothing logged: the walk has no length." }
        let turnedOn = !store.settings.autoSpeed, average = PaceDecision.usualKmh(data.walks, dev: true) ?? kmh
        store.settings.autoSpeed = true
        return "Logged \(Int(metres.rounded())) m in \(PaceDecision.span(metres / (kmh / 3.6))): average \(String(format: "%.1f", average)) km/h. "
            + (turnedOn ? "Turned on “Adjust to how I walk”. " : "")
            + PaceDecision.fit(average, current: store.settings.walkKmh, same: ", so nothing changes.", change: "Restart the app and")
    }
}

/// The speed the tools walk at, 2 to 8 km/h.
private struct WalkSpeedSlider: View {
    static let key = "santiago.walkpace.dev-kmh"
    static func text(_ kmh: Double) -> String { String(format: "%.1f km/h", kmh) }
    @Binding var kmh: Double

    var body: some View {
        // (no `step`: its sixty ticks would be a dotted line)
        Slider(value: Binding(get: { kmh }, set: { kmh = ($0 * 10).rounded() / 10 }), in: 2...8) { Text("Simulated walking speed") }
            .tint(Palette.userBlue)
            .frame(minHeight: 44)
            .accessibilityValue(Text(verbatim: Self.text(kmh)))
    }
}

/// A path tapped on the map, walked at once: the position goes to its end and the walk is logged (index.html `#simPanel`). On a map of its own.
struct DrawWalkScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SettingsStore.self) private var store
    @Environment(WalkPace.self) private var pace
    @Environment(\.dismiss) private var dismiss
    @AppStorage(WalkSpeedSlider.key) private var kmh = 5.0
    @State private var map = MapModel()
    @State private var drawn = DrawnWalk()
    @State private var points: [CLLocationCoordinate2D] = []
    @State private var result = ""

    private var metres: Double { zip(points, points.dropFirst()).reduce(0) { $0 + PaceTracker.distance($1.0, $1.1) } }

    private var status: String {
        if !result.isEmpty { return result }
        switch points.count {
        case 0: return "Tap the map where the walk starts."
        case 1: return "Tap again for the next point. Add as many as you like."
        default: return "\(points.count) points, \(Int(metres.rounded())) m: \(PaceDecision.span(metres / (kmh / 3.6))) at \(WalkSpeedSlider.text(kmh))."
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
            .overlay(alignment: .bottom) { panel }
            .onChange(of: kmh) { result = "" }
            .toolbar(.hidden, for: .navigationBar)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("Simulated walk").type(17, 600).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                NoticeClose(label: "Close the simulated walk") { dismiss() }
            }
            Text(verbatim: status).type(14, line: 19.6).frame(maxWidth: .infinity, minHeight: 39.2, alignment: .topLeading)
                .padding(EdgeInsets(top: 6, leading: 0, bottom: 10, trailing: 0))
            HStack(spacing: 10) {
                Text("Speed").type(14)
                WalkSpeedSlider(kmh: $kmh)
                Text(verbatim: WalkSpeedSlider.text(kmh)).type(14, 600).monospacedDigit().frame(minWidth: 66, alignment: .trailing)
            }
            HStack(spacing: 8) {
                act("Undo") { points.removeLast(); result = "" }.disabled(points.isEmpty)
                act("Clear") { points = []; result = "" }.disabled(points.isEmpty)
                act("Walk it", isMain: true) {
                    guard let end = points.last else { return }
                    app.location.simulate(end)
                    result = "Arrived. " + pace.logWalk(metres: metres, kmh: kmh, store)
                }
                .disabled(points.count < 2)
            }
            .padding(.top, 12)
        }
        .foregroundStyle(Palette.barText)
        .padding(EdgeInsets(top: 14, leading: 16, bottom: 16, trailing: 16))
        .glass(in: RoundedRectangle(cornerRadius: 24, style: .circular), shadow: .shadow)
        .frame(maxWidth: 440)
        .padding(12)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { map.insets = UIEdgeInsets(top: 100, left: 0, bottom: $0 + 24, right: 0) }
    }

    private func act(_ title: LocalizedStringKey, isMain: Bool = false, _ run: @escaping () -> Void) -> some View { Button(title, action: run).buttonStyle(Act(isMain: isMain)) }

    private struct Act: ButtonStyle {
        let isMain: Bool
        @Environment(\.isEnabled) private var isEnabled
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.type(15, 600).foregroundStyle(isMain ? .white : Palette.barText).padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 44)
                .background(isMain ? Palette.userBlue : Palette.rowBg, in: RoundedRectangle(cornerRadius: 12, style: .circular)).contentShape(Rectangle()).opacity(isEnabled ? 1 : 0.4)
        }
    }
}

/// The path tapped so far, on the map.
@Observable
private final class DrawnWalk: MapLayer {
    var points: [CLLocationCoordinate2D] = []

    func attach(to surface: MapSurface) {
        surface.observe { [weak self, weak surface] in
            guard let self, let surface else { return }
            surface.setShapes(points.count > 1 ? [MapShape(id: "path", geometry: .line(points), stroke: UIColor(Palette.tang), width: 5, dash: [0.2, 2])] : [])
            surface.setMarkers(points.enumerated().map { i, at in MapMarker(id: "\(i)", coordinate: at, icon: Self.dot(i == 0 || i == self.points.count - 1 ? 7 : 4.5)) })
        }
    }

    /// (a line 3 wide round a white dot)
    private static func dot(_ radius: CGFloat) -> MapIcon {
        let size = radius * 2 + 3
        return MapIcon(key: "path-dot-\(radius)", size: CGSize(width: size, height: size)) { g, r, _ in
            let c = CGPoint(x: r.midX, y: r.midY)
            MapDraw.disc(g, c, radius + 1.5, UIColor(Palette.tang))
            MapDraw.disc(g, c, radius - 1.5, .white)
        }
    }
}
#endif
