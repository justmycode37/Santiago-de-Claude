#if DEBUG
import CoreLocation
import SwiftUI

/// The scenes of the travelling part for `scripts/dev.sh shot` (App/DebugScene.swift). A real journey is planned ("from>to", nothing:
/// Bern to Zürich HB) and travelled in a moment, by the clock and with fixes, up to the place the scene is about; the blue dot stays
/// where `--loc` puts it.
enum LiveScenes {
    static weak var tracking: TrackingStore?
    static weak var vehicles: LiveVehiclesStore?
    static weak var onboard: OnboardStore?

    static let all: [String: DebugScene.Run] = [
        "tracking-walk": { app, trip in await follow(app, trip) { t in t.steps.firstIndex { $0.isFoot }.map { ($0, 0.45) } } },
        "tracking-wait": { app, trip in await follow(app, trip) { t in t.steps.firstIndex { $0.isFoot }.map { ($0, 1) } } },
        "tracking-ride": { app, trip in await follow(app, trip) { t in t.steps.firstIndex { $0.kind == .ride }.map { ($0, 0.4) } } },
        "tracking-alight": { app, trip in await follow(app, trip) { t in t.steps.firstIndex { $0.kind == .ride }.map { ($0, 0.97) } } },
        "tracking-change": { app, trip in await follow(app, trip.isEmpty ? "Bern>Winterthur, Technikum" : trip) { t in t.steps.firstIndex { $0.kind == .change }.map { ($0, 0.3) } } },
        "tracking-missed": { app, trip in await follow(app, trip, late: 240) { t in t.steps.firstIndex { $0.isFoot }.map { ($0, 0.8) } } },
        "tracking-arrived": { app, trip in await follow(app, trip) { t in (t.steps.count - 1, 1) } },
        "tracking-steps": { app, trip in await all["tracking-ride"]!(app, trip); app.detent = .large },
        "tracking-peek": { app, trip in await all["tracking-walk"]!(app, trip); app.detent = .peek },
        "tracking-timetable": { app, trip in await start(app, trip) },
    ]

    private static func start(_ app: AppModel, _ trip: String) async {
        await DebugScene.plan(app, trip)
        app.open(.journeys)
        for _ in 0..<80 where app.journeys.selected == nil || app.journeys.phase != .loaded { try? await Task.sleep(for: .milliseconds(250)) }
        if let j = app.journeys.selected { app.open(.tracking(j.id)) }
        for _ in 0..<20 where tracking?.trip == nil { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Travels to a share of a step, the last two and a half minutes of it fix by fix, and stays there. `late`: so long after the ride
    /// after it has left.
    private static func follow(_ app: AppModel, _ trip: String, late: Double? = nil, to place: (JourneyTimeline) -> (step: Int, share: Double)?) async {
        await start(app, trip)
        guard let t = tracking?.trip, let (step, share) = place(t), let t0 = t.steps[step].t0 ?? t.steps[..<step].compactMap(\.t1).last else { return }
        let layout = TripLayout(t), t1 = t.steps[step].t1 ?? t0
        var end = t0 + (t1 - t0) * share
        if let late, let leaves = t.steps[step...].first(where: { $0.kind == .ride })?.t0 { end = leaves + late }
        func at(_ time: Double) -> (p: CLLocationCoordinate2D, bearing: Double)? {
            if late != nil || time >= end { return spot(layout, step, share) }
            guard let i = t.steps.indices.last(where: { ($0 <= step) && (t.steps[$0].t0 ?? .infinity) <= time }), let a = t.steps[i].t0 else { return spot(layout, 0, 0) }
            let b = t.steps[i].t1 ?? a
            return spot(layout, i, b > a ? min(1, (time - a) / (b - a)) : 1)
        }
        let clock = tracking!.now - EngineClock.ahead
        for s in stride(from: -150.0, through: 0, by: 1) {
            EngineClock.ahead = end + s - clock
            fix(app, at(end + s))
        }
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            fix(app, at(end))
        }
    }

    private static func spot(_ l: TripLayout, _ i: Int, _ share: Double) -> (p: CLLocationCoordinate2D, bearing: Double)? {
        let line = l.steps[i].line
        guard let p = line.point(atShare: share) else { return nil }
        return (p, FollowCam.lineBearing(line, atKm: share * line.lengthKm) ?? 0)
    }
    private static func fix(_ app: AppModel, _ at: (p: CLLocationCoordinate2D, bearing: Double)?) {
        guard let at else { return }
        app.location.pretend(CLLocation(coordinate: at.p, altitude: 540, horizontalAccuracy: 6, verticalAccuracy: 8, course: at.bearing, speed: -1, timestamp: Date()), heading: at.bearing)
    }
}

#Preview("What to do now") {
    ScrollView {
        VStack(spacing: 12) { ForEach(Array(LiveScenes.guidances.enumerated()), id: \.offset) { TripNowCard(guidance: $1) {} } }.padding(12)
    }
    .background(LinearGradient(colors: [Palette.sun.opacity(0.4), Palette.navy.opacity(0.5)], startPoint: .top, endPoint: .bottom))
}

extension LiveScenes {
    /// One of each thing that is said.
    static var guidances: [Guidance] {
        var train = Kante_V1_Line(), bus = Kante_V1_Line()
        (train.name, train.category, train.mode) = ("1", "IC", .rail)
        (bus.name, bus.category, bus.mode) = ("12", "B", .bus)
        let ic = ShownLine(train, to: "St. Gallen"), b12 = ShownLine(bus, to: "Zentrum Paul Klee")
        func make(_ kind: Guidance.Kind, _ action: Guidance.Action, _ change: (inout Guidance) -> Void) -> Guidance {
            var g = Guidance(kind: kind, action: action, key: "\(action)")
            change(&g)
            return g
        }
        return [
            make(.gps, .walk) { ($0.place, $0.metres, $0.line, $0.toward, $0.leaves, $0.late) = ("Platform 7 A–D", 120, ic, "St. Gallen", "in 4 min", 3); $0.hurry = LiveText.runOrWait(leftS: 240, walkS: 160); $0.cue = "Continue straight" },
            make(.gps, .wait) { ($0.place, $0.line, $0.toward, $0.leaves) = ("Platform 5", ic, "St. Gallen", "in 2 min"); $0.moved = .init(word: "Platform", from: "7", to: "5") },
            make(.gps, .ride) { ($0.place, $0.line, $0.stops, $0.arrivesAt, $0.late, $0.nextStop) = ("Zürich HB", ic, 4, 1_766_490_000, 2, "Olten") },
            make(.gps, .alight) { ($0.place, $0.line, $0.stops, $0.arrivesAt, $0.cue) = ("Zytglogge", b12, 1, 1_766_490_000, "When you get off, head toward the front of the bus"); $0.change = .init(line: ic, place: "Platform 7", at: 1_766_490_300) },
            make(.trouble, .missed) { ($0.line, $0.departure, $0.replan) = (ic, .left(1_766_490_000), true) },
            make(.trouble, .noTime) { ($0.line, $0.place, $0.departure, $0.replan) = (ic, "Olten", .leaves(1_766_490_000), true) },
            make(.trouble, .offRoute) { ($0.metres, $0.replan) = (80, true) },
            make(.gps, .arrived) { _ in },
        ]
    }
}
#endif
