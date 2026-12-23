import SwiftUI

/// The followed journey in the sheet: when it is there and how long still, the trip on one line, another way, the end, and every step
/// with its live times. What to do now stands over the map (`TripNowCard`). Leaving this screen does not end following: "End" does.
struct TrackingScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.openURL) private var openURL
    @State private var focus: StepFocus?
    /// It was followed here: that it is not any more means that it has ended.
    @State private var wasFollowed = false

    var body: some View {
        Group {
            if tracking.follows(journeyID), let trip = tracking.trip {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        TimelineView(.periodic(from: .now, by: 10)) { _ in TripHead(trip: trip, onEnd: end) }
                        if tracking.gpsOff { locationOff }
                        steps(trip)
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
                }
                .sceneScroll()
            } else if wasFollowed {
                SheetNote("This journey has ended", symbol: "flag.checkered").frame(maxHeight: .infinity, alignment: .top)
            } else if app.journeys.journey(id: journeyID) == nil {
                SheetNote("This journey is no longer offered", detail: Text("Go back and choose another one."), symbol: "tram")
                    .frame(maxHeight: .infinity, alignment: .top)
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 120) }
        }
        .navigationTitle(Text("Following"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if !wasFollowed { tracking.start(journeyID: journeyID) }
            wasFollowed = wasFollowed || tracking.follows(journeyID)
        }
        .onChange(of: tracking.isTracking) { _, on in if !on { leave() } }
        .onChange(of: focus) { _, f in show(f) }
        .onDisappear { app.journeys.focusedPart = nil }
    }

    private func steps(_ trip: JourneyTimeline) -> some View {
        var c = SheetContext(app: app, store: app.journeys, journey: trip.journey, now: Date(timeIntervalSince1970: tracking.now))
        (c.riding, c.firstUnboarded) = (tracking.riding, tracking.firstUnboarded)
        return JourneyStepsView(timeline: trip, context: c, focus: $focus, current: tracking.isArrived ? trip.steps.count : tracking.place?.i)
    }

    private var locationOff: some View {
        VStack(alignment: .leading, spacing: 8) {
            QuietLine(text: Text("Location is off: the journey is followed by its timetable."), symbol: "location.slash")
            Button("Turn it on in Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }
                .buttonStyle(.chip())
        }
    }

    private func end() {
        tracking.stop()
        leave()
    }
    private func leave() { app.path.removeAll { $0 == .tracking(journeyID) } }

    /// A step on the map; the map comes back to the traveller with "Back to where you are".
    private func show(_ f: StepFocus?) {
        guard let trip = tracking.trip else { return }
        guard let f else {
            app.journeys.focusedPart = nil
            tracking.camera.start()
            return
        }
        app.journeys.focusedPart = trip.part(ofStep: f.step)
        tracking.camera.pause()
        if app.detent == .large { app.detent = .half }
        if let n = f.direction, case let all = trip.directions(f.step), all.indices.contains(n), !all[n].coordinates.isEmpty {
            app.map.fit(all[n].coordinates, maxZoom: 18.5)
        } else if f.platform, let at = trip.steps[f.step].depAt?.coordinate {
            app.map.show(at, zoom: 18)
        } else { app.map.fit(trip.coordinates(ofStep: f.step), maxZoom: 17) }
    }
}

// MARK: - The head

/// "13:10 · 23 min": when they are there, how long still; the trip on one line; the buttons.
private struct TripHead: View {
    let trip: JourneyTimeline
    let onEnd: () -> Void

    @Environment(TrackingStore.self) private var tracking
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let now = tracking.now, late = Int(((trip.end - Double(trip.journey.arr)) / 60).rounded())
        VStack(alignment: .leading, spacing: 12) {
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10)) : AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            layout {
                VStack(alignment: .leading, spacing: 1) {
                    WrapLayout(spacing: 8, lineSpacing: 2) {
                        Text(verbatim: Guidance.clock(trip.end)).font(.largeTitle.bold().monospacedDigit()).contentTransition(.numericText())
                        DelayText(minutes: late).font(.headline)
                    }
                    Text(verbatim: left(now)).font(.headline).foregroundStyle(.secondary)
                    Text(verbatim: trip.destination).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
                Button(action: onEnd) {
                    Text(tracking.isArrived ? "Done" : "End")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 24)
                        .frame(minHeight: 48)
                        .background(tracking.isArrived ? Palette.accent : Color(hex: 0xA8456B), in: Capsule())
                }
                .buttonStyle(PressFade())
                .accessibilityLabel(tracking.isArrived ? "Done" : "End following")
            }
            TripBarView(trip: trip, share: tracking.share, isUnderWay: now > trip.start || tracking.isByPosition)
            WrapLayout(spacing: 8, lineSpacing: 8) {
                if tracking.camera.state != .on, tracking.isLive, !tracking.gpsOff {
                    Button { tracking.camera.start() } label: { Label("Back to where you are", systemImage: "location.fill") }.buttonStyle(.chip(on: true))
                }
                if !tracking.isArrived {
                    Button { tracking.replan() } label: { Label(tracking.isReplanning ? "Looking for another way…" : "Replan", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(.chip())
                        .disabled(tracking.isReplanning)
                }
            }
        }
    }

    private func left(_ now: Double) -> String {
        if tracking.isArrived { return String(localized: "You have arrived") }
        let toStart = trip.start - now
        if toStart > 60 { return String(localized: "Starts at \(Guidance.clock(trip.start))") }
        return String(localized: "\(SwissTime.shortDuration(Int(max(60, trip.end - max(now, trip.start))))) to go")
    }
}

/// The trip on one line, the part behind them faded, a dot where they are.
struct TripBarView: View {
    let trip: JourneyTimeline
    let share: Double
    let isUnderWay: Bool

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let bar = TripBar(trip, width: size.width), y = size.height - 9, here = share <= 0 ? 0 : share >= 1 ? size.width : bar.x(at: share)
            for (isDone, clip) in [(true, CGRect(x: 0, y: 0, width: here, height: size.height)), (false, CGRect(x: here, y: 0, width: max(0, size.width - here), height: size.height))] {
                var c = context
                c.clip(to: Path(clip))
                c.opacity = isDone ? 0.32 : 1
                draw(bar, y, c)
            }
            guard isUnderWay, share > 0, share < 1 else { return }
            let blue = GraphicsContext.Shading.color(Palette.accentInk)
            context.fill(Path(ellipseIn: CGRect(x: here - 9, y: y - 9, width: 18, height: 18)), with: .color(Palette.accentInk.opacity(0.2)))
            context.fill(Path(ellipseIn: CGRect(x: here - 6, y: y - 6, width: 12, height: 12)), with: .color(.white))
            context.fill(Path(ellipseIn: CGRect(x: here - 4, y: y - 4, width: 8, height: 8)), with: blue)
        }
        .frame(height: 36)
        .dynamicTypeSize(...DynamicTypeSize.xLarge) // (the names stand over the line)
        .padding(.horizontal, -TripBar.pad)
        .accessibilityElement()
        .accessibilityLabel("Along the journey")
        .accessibilityValue(Text(verbatim: "\(Int(share * 100)) %"))
    }

    private func draw(_ bar: TripBar, _ y: Double, _ c: GraphicsContext) {
        let ink = GraphicsContext.Shading.color(.secondary)
        func dot(_ x: Double, _ r: Double) { c.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: ink) }
        for (i, p) in bar.parts.enumerated() {
            let isFirst = i == 0, isLast = i == bar.parts.count - 1
            guard let line = p.line else {
                let a = p.x0 + (isFirst ? 10 : 6), b = p.x1 - (isLast ? 10 : 6), n = max(1, Int(max(0, b - a) / 6) + 1), from = (a + b) / 2 - Double(n - 1) * 3
                for k in 0..<n { dot(from + Double(k) * 6, 1.4) }
                continue
            }
            let a = isFirst ? p.x0 : p.x0 + 4, b = max(a, isLast ? p.x1 : p.x1 - 4)
            var way = Path()
            way.move(to: CGPoint(x: a, y: y))
            way.addLine(to: CGPoint(x: b, y: y))
            c.stroke(way, with: .color(LineColors.color(for: line).stroke), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            let name = c.resolve(Text(verbatim: line.label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary))
            if name.measure(in: CGSize(width: 200, height: 30)).width <= p.x1 - p.x0 + 8 { c.draw(name, at: CGPoint(x: (p.x0 + p.x1) / 2, y: y - 9), anchor: .bottom) }
        }
        if let first = bar.parts.first, let last = bar.parts.last { dot(first.x0, 3.5); dot(last.x1, 3.5) }
    }
}
