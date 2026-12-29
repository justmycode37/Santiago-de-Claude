#if DEBUG
    import CoreLocation
    import SwiftUI

    /// The scenes of the travelling part for `scripts/dev.sh shot` (App/DebugScene.swift). A real journey is planned ("from>to", nothing:
    /// Bern to Zürich HB; "long" and "levels": those that are always the same, without the engine) and travelled in a moment, by the clock and with fixes, up
    /// to the place the scene is about; the blue dot stays where `--loc` puts it.
    enum LiveScenes {
        static weak var tracking: TrackingStore?
        static weak var vehicles: LiveVehiclesStore?
        static weak var onboard: OnboardStore?
        static weak var reminders: ReminderCenter?
        /// How high the sheet stands while a journey is followed.
        private static var sheet: PresentationDetent?
        /// The stops on the way are opened to be changed.
        private(set) static var opensVias = false

        /// A time to leave is set, in 40 minutes.
        static func remind() async {
            for _ in 0 ..< 40 where reminders == nil { try? await Task.sleep(for: .milliseconds(250)) }
            reminders?.rules = TripReminders(leave: .init(
                trip: "Zürich HB|scene",
                at: AppClock.now.timeIntervalSince1970 + 2400,
                body: ""
            ))
        }

        static let all: [String: DebugScene.Run] = [
            "tracking-walk": { app, trip in await follow(app, trip) { t in t.steps.firstIndex { $0.isFoot }.map { (
                $0,
                0.45
            ) } } },
            // at the start of a steep walk down the Kirchgasse in Zurich (`--loc 47.370266,8.545182`)
            "tracking-hill": { app, trip in await follow(
                app,
                trip.isEmpty ? "47.370266,8.545182>47.3698132,8.5446036" : trip
            ) { t in t.steps.firstIndex { $0.isFoot }.map { ($0, 0) } } },
            "tracking-wait": { app, trip in await follow(app, trip) { t in
                t.steps.firstIndex { $0.isFoot }.map { ($0, 1) }
            } },
            // (rides on: for a film of the map going with them, and what the app keeps in the background)
            "tracking-film": { app, trip in await follow(app, trip.isEmpty ? "long" : trip, rolls: true) { t in
                t.steps.firstIndex { $0.kind == .ride }.map { (
                    $0,
                    0.4
                ) }
            } },
            "tracking-ride": { app, trip in await follow(app, trip) { t in
                t.steps.firstIndex { $0.kind == .ride }.map { (
                    $0,
                    0.4
                ) }
            } },
            "tracking-alight": { app, trip in await follow(app, trip) { t in
                t.steps.firstIndex { $0.kind == .ride }.map { (
                    $0,
                    0.97
                ) }
            } },
            "tracking-change": { app, trip in
                await follow(app, trip.isEmpty ? "Bern>Winterthur, Technikum" : trip) { t in
                    t.steps.firstIndex { $0.kind == .change }.map { (
                        $0,
                        0.3
                    ) }
                }
            },
            // so far on the way from platform 11 to 41/42 of Zürich HB, down over its levels: "tracking-levels:0.45"
            // (and after a comma the level they look at by hand: "tracking-levels:0.45,-3")
            "tracking-levels": { app, how in
                let x = how.split(separator: ",").compactMap { Double($0) }
                if x.count > 1 {
                    // (a debug build takes half a minute over the levels of Zürich; and where they are is known a little later)
                    Task {
                        while app.map.levels.here == nil { try? await Task.sleep(for: .seconds(1)) }
                        app.map.levels.choose(x[1])
                    }
                }
                await follow(app, "levels") { t in
                    t.steps.firstIndex { $0.kind == .change }.map { ($0, x.first ?? 0.45) }
                }
            },
            // there, but by other stairs than the way says, so many seconds of it: "tracking-astray:60"
            "tracking-astray": { app, seconds in
                Task { await stray(seconds: Double(seconds) ?? 60) }
                await follow(app, "levels") { t in t.steps.firstIndex { $0.kind == .change }.map { ($0, 0) } }
            },
            "tracking-missed": { app, trip in
                app.journeys
                    .query = .picked(arriveBy: false,
                                     Date().addingTimeInterval(-1500)) // (a train that has really left)
                await follow(app, trip, isLate: true) { t in t.steps.firstIndex { $0.isFoot }.map { ($0, 0.8) } }
            },
            "tracking-arrived": { app, trip in await follow(app, trip.isEmpty ? "Bern>47.3745,8.5430" : trip) { t in
                t.steps.lastIndex { $0.isFoot }.map { (
                    $0,
                    1
                ) }
            } },
            "tracking-steps": { app, trip in sheet = .large; await all["tracking-ride"]!(app, trip) },
            "tracking-half": { app, trip in sheet = .half; await all["tracking-walk"]!(app, trip) },
            // by two stops, with their list open; without them ("tracking-via") the search for one
            "tracking-vias": { app, trip in
                opensVias = true
                app.journeys
                    .via = .chain([("Olten", 47.3520, 7.9077, 1200), ("Aarau", 47.3914, 8.0513, 0)].map { JourneyVia(
                        place: JourneyEnd(title: $0.0, latitude: $0.1, longitude: $0.2),
                        stayS: $0.3
                    ) })
                await all["tracking-ride"]!(app, trip)
            },
            "tracking-via": { app, trip in opensVias = true; await all["tracking-ride"]!(app, trip) },
            // on its last ride in a tunnel; with a long name ("Bern>Oberdiessbach") there is most to say
            "tracking-offline": { app, trip in tracking?.isPretendingOffline = true; await all["tracking-pull"]!(
                app,
                trip
            ) },
            // on its last ride, for a pull on the sheet's list (SantiagoUITests/SheetPullTests.swift)
            "tracking-pull": { app, trip in sheet = .half; await follow(app, trip) { t in
                t.steps.lastIndex { $0.kind == .ride }.map { (
                    $0,
                    0.4
                ) }
            } },
            // (following goes on for ever: what comes on top of it, comes of itself)
            "tracking-offer": { app, trip in
                Task { try? await Task.sleep(for: .seconds(12)); tracking?.pretendOffer() }
                await all["tracking-ride"]!(app, trip)
            },
            "tracking-resume": { app, trip in
                Task { try? await Task.sleep(for: .seconds(12)); tracking?.pretendLeftOff() }
                await start(app, trip)
            },
            "tracking-gone": { app, trip in
                Task { try? await Task.sleep(for: .seconds(12)); tracking?.pretendLeftOff(isGone: true) }
                await start(app, trip)
            },
            "tracking-elsewhere": { app, trip in
                Task { try? await Task.sleep(for: .seconds(12)); app.popToRoot(); app.detent = .half }
                await all["tracking-ride"]!(app, trip)
            },
            // a vehicle near Bern station; "line:6" a line's
            "vehicle": { app, _ in
                app.settings.settings.liveVehicles = true
                app.map.show(CLLocationCoordinate2D(latitude: 46.9482, longitude: 7.4420), zoom: 16, animated: false)
                for _ in 0 ..< 60
                    where vehicles?.vehicles.isEmpty != false { try? await Task.sleep(for: .milliseconds(250)) }
                guard let v = vehicles?.vehicles.first(where: { $0.live }) ?? vehicles?.vehicles.first else { return }
                app.open(.vehicle(v.id))
            },
            "vehicle-trace": { app, _ in if let vehicles { await VehicleTrace.run(app, vehicles) } },
            "vehicle-full": { app, _ in await all["vehicle"]!(app, ""); app.detent = .large },
            // opened from a list of places, which it lies over
            "vehicle-list": { app, _ in
                await SearchScenes.all["list"]!(app, "")
                for _ in 0 ..< 40
                    where SearchScenes.store?.list?.places
                    .isEmpty != false { try? await Task.sleep(for: .milliseconds(250)) }
                await all["vehicle-full"]!(app, "")
            },
            "line": { app, text in
                app.map.show(CLLocationCoordinate2D(latitude: 46.9482, longitude: 7.4420), zoom: 14, animated: false)
                let from = LatLon(CLLocationCoordinate2D(latitude: 46.9482, longitude: 7.4420))
                guard let q = LineSearch.query(text.isEmpty ? "tram 6" : text) else { return }
                let found = await LineSearch.find(q, from: from) { box in
                    try? await app.kante.vehicles(.with { $0.bbox = LiveBox(
                        south: box.south,
                        west: box.west,
                        north: box.north,
                        east: box.east
                    ).proto }).vehicles
                }
                guard let line = found.first else { return }
                vehicles?.show(line: line)
                app.open(.line)
            },
            "onboard": { app, _ in await board(app) },
            "onboard-ask": { app, _ in
                app.to = await DebugScene.place("Bern, Wankdorf Bahnhof", app)
                app.open(.journeys)
            },
            "onboard-chosen": { app, _ in
                await board(app)
                if case .pick(let picks, _)? = onboard?.state, let p = picks.first { await onboard?.choose(p) }
            },
            // "Start" on another journey: whether the one under way is to end
            "tracking-start-other": { app, trip in
                Task {
                    try? await Task.sleep(for: .seconds(14))
                    if let tracking,
                       let other = app.journeys.journeys
                           .first(where: { !app.journeys.isFollowed($0) }) { app.detent = .large; tracking.open(other) }
                }
                await all["tracking-ride"]!(app, trip)
            },
            // the destination's pin was moved: whether the trip under way is to end
            "tracking-pin-moved": { app, trip in
                Task {
                    try? await Task.sleep(for: .seconds(14))
                    if let tracking, let search = SearchScenes.store,
                       let end = tracking.own?.to.coordinate
                    { _ = tracking.movePin(
                        .to,
                        to: .init(latitude: end.latitude + 0.002, longitude: end.longitude),
                        isFollowed: true,
                        search
                    ) }
                }
                await all["tracking-ride"]!(app, trip)
            },
            // a dropped pin's card, and the wait for a tap, on the way
            "tracking-pin": { app, trip in
                Task { try? await Task.sleep(for: .seconds(14)); await SearchScenes.all["place-pin"]!(app, "") }
                await all["tracking-ride"]!(app, trip)
            },
            "tracking-pick-on-map": { app, trip in
                Task { try? await Task.sleep(for: .seconds(14)); SearchScenes.pickOnMap(.underWay) }
                await all["tracking-ride"]!(app, trip)
            },
            "tracking-timetable": { app, trip in await start(app, trip) },
            // in a train that is on its way now, the phone in its front half and the train 40 s behind what the engine says: "own-train:46.9655,7.4654,17,60" (where it is looked for, zoom, tilt)
            "own-train": { app, at in await OwnScenes.free(app, at) },
            // the same on the ride of a followed journey, which goes on: "own-ride:0.3" from that share of it on
            "own-ride": { app, share in await OwnScenes.followed(app, share) },
            // what that costs with as many vehicles round it as the map ever has, and with its own alone; into the file of `-santiago.trace` (some 90 s)
            "own-ride-meter": { app, share in
                let meter = Task { await OwnScenes.meter(app) }
                await OwnScenes.followed(app, share)
                await meter.value
            },
        ]

        /// As if on a tram that is on its way near Bern station.
        private static func board(_ app: AppModel) async {
            app.to = await DebugScene.place("Bern, Wankdorf Bahnhof", app)
            app.open(.journeys)
            let box = OnboardModel.box(around: .init(latitude: 46.9482, longitude: 7.4420), half: 900)
            guard let v = try? await app.kante.vehicles(.with { $0.bbox = box.proto }).vehicles
                .first(where: { $0.hasPoint && $0.line.mode == .tram }) else { return }
            fix(app, (v.point.coordinate, Double(v.heading)))
            await onboard?.find()
        }

        static func start(_ app: AppModel, _ trip: String) async {
            if trip == "long" { // (always the same journey: `SceneTrip`)
                (app.from, app.to) = (SceneTrip.thun, SceneTrip.winterthur)
                await app.journeys.pretend(SceneTrip.long(now: AppClock.now), ago: 0)
            } else if trip == "levels" {
                (app.from, app.to) = (SceneTrip.bern, SceneTrip.winterthur)
                await app.journeys.pretend(SceneTrip.levels(now: AppClock.now), ago: 0)
            } else { await DebugScene.plan(app, trip) }
            app.open(.journeys)
            for _ in 0 ..< 80
                where app.journeys.selected == nil || app.journeys
                .phase != .loaded { try? await Task.sleep(for: .milliseconds(250)) }
            if let j = app.journeys.selected { app.open(.tracking(j.id)) }
            for _ in 0 ..< 20 where tracking?.trip == nil { try? await Task.sleep(for: .milliseconds(100)) }
        }

        /// Travels to a share of a step, the last two and a half minutes of it fix by fix, and stays there. `isLate`: they are
        /// there only now, whatever has left meanwhile.
        private static func follow(
            _ app: AppModel,
            _ trip: String,
            isLate: Bool = false,
            rolls: Bool = false,
            to place: (JourneyTimeline) -> (step: Int, share: Double)?
        ) async {
            await start(app, trip)
            guard let t = tracking?.trip, let (step, share) = place(t),
                  let t0 = t.steps[step].t0 ?? t.steps[..<step].compactMap(\.t1).last else { return }
            let t1 = t.steps[step].t1 ?? t0
            var layout = TripLayout(t), end = t0 + (t1 - t0) * share
            if isLate { end = tracking!.now }
            func at(_ time: Double) -> (p: CLLocationCoordinate2D, bearing: Double)? {
                if isLate || (!rolls && time >= end) { return spot(layout, step, share) }
                guard let i = t.steps.indices.last(where: { ($0 <= step) && (t.steps[$0].t0 ?? .infinity) <= time }),
                      let a = t.steps[i].t0
                else { return spot(
                    layout,
                    0,
                    0
                ) }
                let b = t.steps[i].t1 ?? a
                return spot(layout, i, b > a ? min(1, (time - a) / (b - a)) : 1)
            }
            app.detent = sheet ?? .peek
            let clock = tracking!.now - EngineClock.ahead
            for s in stride(from: -150.0, through: 0, by: 1) {
                EngineClock.ahead = end + s - clock
                fix(app, at(end + s))
            }
            let began = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                // (its lines may be others by now: the way through a 3D station comes after the start, and can be far from the engine's)
                // (not the way worked out anew from where they are: the same share of that is somewhere else)
                if let now = tracking?.trip, now.steps.count == t.steps.count,
                   now.steps[step].reroute == nil { layout = TripLayout(now) }
                fix(app, at(end + (rolls ? Date().timeIntervalSince(began) : 0)))
            }
        }

        /// Walks through Zürich HB from where the change begins, down the nearest stairs its way does not take, and tells of it as the phone's sensors would. Then they stand there.
        private static func stray(seconds: Double) async {
            for _ in 0 ..< 240
                where tracking?.trip
                .flatMap(
                    { t in tracking?.currentStep.map { t.steps[$0].kind == .change && t.steps[$0].isStations } }
                ) !=
                true { try? await Task.sleep(for: .milliseconds(500)) }
            try? await Task.sleep(for: .seconds(3))
            typealias R = StationRouter
            guard let tracking, let i = tracking.currentStep, let t = tracking.trip,
                  let c = t.steps[i].lines.first?.first, let to = JourneyStations(
                      t,
                      destination: nil
                  ).ends(ofWalk: i)?.to, let m = try? await Station3DLoader.shared.model("zurich"),
                  case let g = R.prepare(m), case let start = R.Endpoint.position(m.toLocal(c), level: 0),
                  case let goal = to.endpoint(in: m), let planned = R.plan(
                      m,
                      start,
                      goal,
                      .init()
                  ) else { return }
            let taken = Set(planned.r.segs.map(\.edge)),
                flights = m.graph.edges.indices.filter { g.ok[$0] && !taken.contains($0) && [
                    "stairs",
                    "escalator"
                ].contains(m.graph.edges[$0].kind) && !m.graph.edges[$0].oneway }
            let ways = flights.compactMap { e -> [Station3D.XYL]? in
                let a = g.nodes[g.EA[e]].level == 0 ? g.EA[e] : g.EB[e], b = a == g.EA[e] ? g.EB[e] : g.EA[e]
                guard g.nodes[a].level == 0, g.nodes[b].level < 0, let one = R.plan(m, start, .node(a), .init()),
                      one.r.pts.allSatisfy({ $0.level == 0 }), let two = R.plan(
                          m,
                          .node(b),
                          goal,
                          .init()
                      ) else { return nil }
                return one.r.pts + two.r.pts
            }
            func length(_ w: [Station3D.XYL]) -> Double {
                var sum = 0.0
                for (a, b) in zip(w, w.dropFirst()) { sum += hypot(
                    hypot(a.x - b.x, a.y - b.y),
                    m.z(a.level) - m.z(b.level)
                ) }
                return sum
            }
            guard let way = ways.min(by: { length($0) < length($1) }) else { return }
            var walked = 0.0
            while !Task.isCancelled {
                var left = walked * 1.3, p = way[0]
                for (a, b) in zip(way, way.dropFirst()) {
                    let l = length([a, b]), s = l > 0 ? min(1, left / l) : 1
                    p = .init(a.x + s * (b.x - a.x), a.y + s * (b.y - a.y), a.level + s * (b.level - a.level))
                    left -= l
                    if left <= 0 { break }
                }
                let level = m.levels.floor(of: p.level), high = m.z(p.level)
                let at = IndoorEstimate(
                    x: p.x,
                    y: p.y,
                    li: 0,
                    level: level,
                    levelProb: 1,
                    levelProbs: [level: 1],
                    sigma: 3,
                    confident: true
                )
                tracking.pretendedReading = .init(
                    estimate: at,
                    height: high,
                    steps: Int(walked * 1.9),
                    hasPressure: true,
                    guesses: [SIMD4(p.x, p.y, high, 1)]
                )
                walked = min(walked + 0.33, seconds)
                try? await Task.sleep(for: .milliseconds(330))
            }
        }

        private static func spot(_ l: TripLayout, _ i: Int,
                                 _ share: Double) -> (p: CLLocationCoordinate2D, bearing: Double)?
        {
            let line = l.steps[i].line
            guard let p = line.point(atShare: share) else { return nil }
            return (p, FollowCam.lineBearing(line, atKm: share * line.lengthKm) ?? 0)
        }
        private static func fix(_ app: AppModel, _ at: (p: CLLocationCoordinate2D, bearing: Double)?) {
            guard let at else { return }
            app.location.pretend(
                CLLocation(coordinate: at.p, altitude: 540, horizontalAccuracy: 6, verticalAccuracy: 8,
                           course: at.bearing, speed: -1, timestamp: Date()),
                heading: at.bearing
            )
        }
    }

    #Preview("What to do now") {
        ScrollView {
            VStack(alignment: .leading, spacing: 36) {
                ForEach(Array(LiveScenes.guidances.enumerated()), id: \.offset) { NowHead(guidance: $1) }
            }.padding(20)
        }
    }

    extension LiveScenes {
        /// One of each thing that is said.
        static var guidances: [Guidance] {
            var train = Kante_V1_Line(), bus = Kante_V1_Line()
            (train.name, train.category, train.mode) = ("1", "IC", .rail)
            (bus.name, bus.category, bus.mode) = ("12", "B", .bus)
            let ic = ShownLine(train, to: "St. Gallen"), b12 = ShownLine(bus, to: "Zentrum Paul Klee")
            func make(_ kind: Guidance.Kind, _ action: Guidance.Action,
                      _ change: (inout Guidance) -> Void) -> Guidance
            {
                var g = Guidance(kind: kind, action: action, key: "\(action)")
                change(&g)
                return g
            }
            return [
                make(.gps, .walk) { ($0.place, $0.metres, $0.line, $0.toward, $0.leaves, $0.late) = (
                    "Platform 7 A–D",
                    120,
                    ic,
                    "St. Gallen",
                    "in 4 min",
                    3
                ); $0.hurry = LiveText.runOrWait(leftS: 240, walkS: 160); $0.cue = "Continue straight" },
                make(.gps, .wait) { ($0.place, $0.line, $0.toward, $0.leaves) = (
                    "Platform 5",
                    ic,
                    "St. Gallen",
                    "in 2 min"
                ); $0.moved = .init(kind: .platform, from: "7", to: "5") },
                make(.gps, .ride) { ($0.place, $0.line, $0.stops, $0.arrivesAt, $0.late, $0.nextStop) = (
                    "Zürich HB",
                    ic,
                    4,
                    1_766_490_000,
                    2,
                    "Olten"
                ) },
                make(.gps, .alight) { ($0.place, $0.line, $0.stops, $0.arrivesAt, $0.cue) = (
                    "Zytglogge",
                    b12,
                    1,
                    1_766_490_000,
                    "When you get off, head toward the front of the bus"
                ); $0.change = .init(line: ic, place: "Platform 7", at: 1_766_490_300) },
                make(.trouble, .missed) { ($0.line, $0.departure, $0.replan) = (ic, .left(1_766_490_000), true) },
                make(.trouble, .noTime) { ($0.line, $0.place, $0.departure, $0.replan) = (
                    ic,
                    "Olten",
                    .leaves(1_766_490_000),
                    true
                ) },
                make(.trouble, .offRoute) { ($0.metres, $0.replan) = (80, true) },
                make(.gps, .arrived) { _ in },
            ]
        }
    }
#endif
