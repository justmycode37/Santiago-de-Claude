import CoreLocation
import SwiftUI

extension View {
    /// Where a scene looks further down a screen (`-santiago.scene-scroll 0.5`).
    @ViewBuilder func sceneScroll() -> some View {
        #if DEBUG
            if let anchor = JourneyScenes.anchor { defaultScrollAnchor(anchor) } else { self }
        #else
            self
        #endif
    }
}

#if DEBUG
    /// The journeys' scenes for `scripts/dev.sh shot` (App/DebugScene.swift). A trip is "from>to" as in `journeys`, nothing: Bern to
    /// Zürich HB. `-- -santiago.scene-scroll 0.5` starts the scrolled screens half way down, 1 at their end.
    enum JourneyScenes {
        static var anchor: UnitPoint? {
            let d = UserDefaults.standard
            return d.object(forKey: "santiago.scene-scroll") == nil ? nil : UnitPoint(
                x: 0.5,
                y: d.double(forKey: "santiago.scene-scroll")
            )
        }
        /// What the timeline has unfolded from the start, the sheet over the trip, and the step the map looks at.
        static var unfolded: Set<String> = []
        static var sheet: Sheet?
        static var step: StepFocus?
        /// An add-on that offers a way and covers the start, for the scenes "journeys-offer" and "journey-offer".
        static var addons: [any TripAddon] {
            ProcessInfo.processInfo.environment["SANTIAGO_SCENE"]?.contains("-offer") == true ? [SceneAddon()] : []
        }
        enum Sheet: Equatable { case time, options, pick(TripEnd, String) }

        static let all: [String: DebugScene.Run] = [
            // the list
            "journeys-full": { app, trip in await list(app, trip); app.detent = .large },
            "journeys-via": { app, trip in
                let olten = await DebugScene.place("Olten", app)
                app.journeys.via = olten.map { JourneyVia(place: JourneyEnd($0), stayS: 900) }
                await list(app, trip)
                app.detent = .large
            },
            "journeys-arrive": { app, trip in
                app.journeys.query = .picked(
                    arriveBy: true,
                    SwissTime.calendar.date(
                        bySettingHour: 9,
                        minute: 0,
                        second: 0,
                        of: AppClock.now.addingTimeInterval(86400)
                    )!
                )
                await list(app, trip)
                app.detent = .large
            },
            // the destination's pin in the hand; let go it stands where it is, and the journeys are planned to there
            "journeys-pin-held": { app, trip in
                await list(app, trip.isEmpty ? "46.9466,7.4440>46.9480,7.4590" : trip)
                try? await Task.sleep(for: .seconds(4))
                holdPin(app)
            },
            "journeys-pin-moved": { app, trip in
                await all["journeys-pin-held"]!(app, trip)
                try? await Task.sleep(for: .seconds(1))
                app.map.hostView().letGo()
            },
            "journeys-walk": { app, trip in
                await list(app, trip.isEmpty ? "46.9466,7.4440>46.9480,7.4590" : trip)
                if let w = app.journeys.walkOnly { app.journeys.select(w) }
            },
            "journeys-start": { app, _ in (app.from, app.to) = (nil, nil); app.open(.journeys); app.detent = .large },
            "journeys-loading": { app, trip in await pretend(app, trip, .loading) },
            "journeys-none": { app, trip in await pretend(app, trip, .noRoute) },
            "journeys-busy": { app, trip in await pretend(app, trip, .failed(JourneyTrip.Message.unavailable)) },
            "journeys-time": { app, trip in sheet = .time; await list(app, trip) },
            "journeys-vias": { app, trip in
                await all["journeys-via"]!(app, trip)
                let more = [("Aarau", 47.3914, 8.0513, 0), ("Baden", 47.4764, 8.3077, 1800)].map { JourneyVia(
                    place: JourneyEnd(title: $0.0, latitude: $0.1, longitude: $0.2),
                    stayS: $0.3
                ) }
                app.journeys.via = .chain(app.journeys.vias + more)
                app.planTripAgain()
            },
            "journeys-options": { app, trip in sheet = .options; await all["journeys-via"]!(app, trip) },
            "journeys-pick": { app, text in sheet = .pick(.to, text); await list(app, "") },
            "journeys-pick-from": { app, text in sheet = .pick(.from, text); await list(app, "") },
            "journeys-saved": { app, trip in
                await list(app, trip)
                if !app.journeys.isSaved { app.journeys.toggleSaved() }
                try? await Task.sleep(for: .seconds(1))
                app.journeys.end()
                (app.from, app.to) = (nil, nil)
                app.detent = .large
            },
            "journeys-back": { app, stop in // the list, asked for on a stop's board
                await all["board"]!(app, stop)
                app.from = await DebugScene.place("Bern", app)
                app.to = await DebugScene.place("Luzern", app)
                app.open(.journeys)
                app.detent = .large
            },
            "journeys-notice": { app, trip in
                await list(app, trip)
                for _ in 0 ..< 2 where app.journeys.notice == nil { app.journeys.toggleSaved() }
            },
            "journeys-offer": { app, trip in await list(app, trip); app.detent = .large },
            "journey-offer": { app, trip in await one(app, trip) },
            "journeys-link": { app, trip in await shared(app, trip) },
            "journeys-gone": { app, trip in await shared(app, trip) { ($0.rides, $0.core) = ("gone", nil) } },
            "journeys-join": { app, trip in
                await shared(app, trip)
                await ready(app)
                app.journeys.joinTrip()
                if let start = await DebugScene
                    .place("Thun", app) { app.from = start; app.journeys.startPicked(); app.journeys.plan() }
                await ready(app)
                app.detent = .large
            },
            // the timetable's page (App/Shell/ShellScenes.swift has "timetable", "timetable-start" and "timetable-journey")
            "timetable-stand-in": { app, _ in
                SearchScenes.fill(); app.settings.settings.liveVehicles = false; app.page = .now
            }, // (for SantiagoUITests)
            "timetable-none": { app, trip in app.page = .now; await pretend(app, trip, .noRoute) },
            "timetable-busy": { app, trip in app.page = .now; await pretend(
                app,
                trip,
                .failed(JourneyTrip.Message.unavailable)
            ) },
            "timetable-first": { app, _ in SearchScenes.empty(); app.page = .now; app.open(.journeys) },
            "timetable-vias": { app, trip in app.page = .now; await all["journeys-vias"]!(app, trip) },
            "timetable-vias-options": { app, trip in app.page = .now; sheet = .options; await all["journeys-vias"]!(
                app,
                trip
            ) },
            "timetable-via": { app, trip in app.page = .now; await all["journeys-via"]!(app, trip) },
            "journeys-pin": { app, trip in await all["journeys-via"]!(app, trip); await SearchScenes.all["place-pin"]!(
                app,
                ""
            ) }, // (it can be one more stop)
            "timetable-pick-on-map": { app, trip in
                app.page = .now; await all["journeys-via"]!(app, trip); SearchScenes.pickOnMap(.trip(.via(0)))
            },
            // a cancelled train, one with an operator's notice that is translated, and a list of four minutes ago: always the same (`SceneTrip`).
            // timetable-disrupted:off and :notice open the cancelled one and the one with the notice
            "timetable-disrupted": { app, which in
                app.page = .now
                (app.from, app.to) = (SceneTrip.bern, SceneTrip.zurich)
                if AppText.language.tag.hasPrefix("en") { OperatorTexts.shared.pretend(
                    SceneTrip.notice,
                    says: SceneTrip.translated
                ) }
                await app.journeys.pretend(SceneTrip.answer(now: AppClock.now), ago: 240)
                app.open(.journeys)
                if !which.isEmpty { app.open(.journeyDetail(which)) }
            },
            "timetable-more": { app, trip in
                app.page = .now; await list(app, trip); app.journeys.pretendMore()
            }, // later ones are on their way (at the list's end)
            "timetable-map": { app, trip in // "Show on map" on the page: the sheet comes up with the journeys in it
                app.page = .now
                await list(app, trip)
                app.showOnMap()
            },
            "timetable-step": { app, trip in // a step tapped on the page: over the map
                app.page = .now
                await one(app, trip)
                app.journeys.stepWanted = StepFocus(step: 1)
                app.showOnMap()
            },
            // a journey
            "journey-full": { app, trip in await one(app, trip) },
            "journey-open": { app, trip in
                for i in 0 ..< 12 { for k in [
                    "stops-\(i)-0",
                    "stops-\(i)-1",
                    "board-\(i)",
                    "ways-\(i)",
                    "walk-\(i)",
                    "change-\(i)"
                ] { unfolded.insert(k) } }
                await one(app, trip)
            },
            "journey-step": { app, trip in step = StepFocus(step: 1); await one(app, trip); app.detent = .half },
            // the change over three levels of Zürich HB (`SceneTrip.levels`), only looked at: the map is at the level it ends on
            "journey-levels": { app, _ in
                step = StepFocus(step: 1)
                (app.from, app.to) = (SceneTrip.bern, SceneTrip.winterthur)
                await app.journeys.pretend(SceneTrip.levels(now: AppClock.now), ago: 0)
                app.open(.journeys)
                app.open(.journeyDetail("levels"))
                app.detent = .half
            },
            "journey-half": { app, trip in await one(app, trip); app.detent = .half },
            // the strip beside the steps: a change that works at several stops and one with a walk, always the same (`SceneTrip.ladder`). "journey-strip:2" looks at
            // step 2 (1, 3, 5 rides, 2 and 4 changes), "2,open" with everything unfolded; journey-strip-offer: an add-on's way before it, "0,ride" without
            // the first walk (0, 2, 4 rides), at half height
            "journey-strip": { app, how in
                let parts = how.split(separator: ",").map(String.init)
                step = parts.first.flatMap { Int($0) }.map { StepFocus(step: $0) }
                if parts.contains("open") { for i in 0 ..< 6 { unfolded.formUnion(["stops-\(i)-0", "change-\(i)"]) } }
                (app.from, app.to) = (SceneTrip.olten, SceneTrip.winterthur)
                await app.journeys.pretend(
                    SceneTrip.ladder(now: AppClock.now, walksThere: !parts.contains("ride")),
                    ago: 0
                )
                app.open(.journeys)
                app.open(.journeyDetail("ladder"))
                app.detent = parts.contains("ride") ? .half : .large
            },
            "journey-strip-offer": { app, how in await all["journey-strip"]!(app, how) },
            "journey-shared": { app, trip in
                await shared(app, trip)
                await ready(app)
                if let j = app.journeys.selected { app.open(.journeyDetail(j.id)); app.detent = .large }
            },
            "journey-track": { app, trip in
                await list(app, trip)
                // (one that arrives late, if there is one: the bar says so)
                let late = app.journeys.journeys
                    .first {
                        app.journeys.timelines[$0.id]?.rides.last
                            .map {
                                ($0.to.live(arrival: true) ?? 0) - (
                                    $0.to.timetabledArr.map(Double.init) ?? .infinity
                                ) >=
                                    60
                            } == true
                    }
                if let j = late ?? app.journeys.selected {
                    app.journeys.select(j)
                    app.open(.journeyDetail(j.id))
                    app.open(.tracking(j.id))
                    app.detent = .half
                }
            },
            // the way through a station between two trains, looked at while the journey is followed: "Oberdiessbach>Zug@Luzern", in the world "…@Luzern/3d"
            "journey-change": { app, text in
                let parts = text.split(separator: "@").map(String.init),
                    at = (parts.last ?? "").split(separator: "/").map(String.init)
                app.settings.settings.map3d = at.last == "3d"
                await list(app, parts.first ?? "")
                func change(_ t: JourneyTimeline?) -> Int? {
                    t?.steps.firstIndex { s in
                        s.kind == .change && s.from.map { t!.rides[$0].to.stopName == at.first } ?? false
                    }
                }
                guard let j = app.journeys.journeys.first(where: { change(app.journeys.timelines[$0.id]) != nil }),
                      let i = change(app.journeys.timelines[j.id]) else { return }
                app.journeys.select(j)
                app.open(.tracking(j.id))
                for _ in 0 ..< 60
                    where LiveScenes.tracking?.trip?.steps[i]
                    .isStations != true { try? await Task.sleep(for: .milliseconds(250)) }
                app.detent = .half
                try? await Task.sleep(for: .seconds(2))
                LiveScenes.tracking?.look(at: StepFocus(step: i))
            },
            "journey-gone": { app, _ in app.open(.journeyDetail("nothing")) },
            // departures: a stop's number, and a platform after a slash
            "board": { app, stop in
                let parts = stop.split(separator: "/").map(String.init), uic = Int(parts.first ?? "") ?? 8_507_000
                guard let s = await (app.stops as? StopStore)?.load()?.pack.stop(uic: uic) else { return }
                app.open(.departures(s.place(edge: parts.count > 1 ? s.edges.first { $0.key == parts[1] } : nil)))
            },
            "board-full": { app, stop in await all["board"]!(app, stop); app.detent = .large },
        ]

        private static func ready(_ app: AppModel) async {
            for _ in 0 ..< 80
                where app.journeys.selected == nil || app.journeys
                .phase != .loaded { try? await Task.sleep(for: .milliseconds(250)) }
        }
        /// Takes hold of the pin at the end and moves it to the middle of what is seen of the map.
        private static func holdPin(_ app: AppModel) {
            let host = app.map.hostView()
            guard let at = host.surfaces.lazy.compactMap({ $0.markers["end"]?.coordinate }).first else { return }
            let foot = host.view.point(for: at), head = CGPoint(x: foot.x, y: foot.y - 18)
            if host.lift(at: head) { host.drag(to: CGPoint(
                x: host.view.bounds.width * 0.55,
                y: host.view.bounds.height * 0.42
            )) }
        }
        private static func list(_ app: AppModel, _ trip: String) async {
            await DebugScene.plan(app, trip)
            app.open(.journeys)
            await ready(app)
        }
        private static func one(_ app: AppModel, _ trip: String) async {
            await list(app, trip)
            if let j = app.journeys.selected { app.open(.journeyDetail(j.id)); app.detent = .large }
        }
        private static func pretend(_ app: AppModel, _ trip: String, _ phase: JourneyStore.Phase) async {
            await list(app, trip)
            app.journeys.pretend(phase)
            app.detent = .large
        }
        /// Opens the trip's best journey from its own (long) link, as a friend would.
        private static func shared(
            _ app: AppModel,
            _ trip: String,
            change: (inout SharedJourney) -> Void = { _ in }
        ) async {
            await list(app, trip)
            guard let t = app.journeys.timeline, let from = app.from, let to = app.to else { return }
            var s = t.forAll(t.shown(
                from: JourneyEnd(from),
                to: JourneyEnd(to),
                arriveBy: false,
                options: app.settings.settings.planOptions
            ))
            change(&s)
            if let link = await s.shareLink(
                save: { _ in throw KanteError(reason: .off) },
                engine: KanteClient.defaultURL
            ) { await app.journeys.open(link: link.url) }
        }
    }

    /// Bern to Zürich on a bad day. (The trains leave in half an hour and more: until then nobody asks the engine for their live times, which
    /// it does not know.) And Thun to Winterthur, to be followed.
    enum SceneTrip {
        static let bern = AppPlace(
            id: "scene-bern",
            name: "Bern",
            coordinate: .init(latitude: 46.9488, longitude: 7.4391),
            kind: .stop
        )
        static let zurich = AppPlace(
            id: "scene-zurich",
            name: "Zürich HB",
            coordinate: .init(latitude: 47.3782, longitude: 8.5403),
            kind: .stop
        )
        static let notice = "Zwischen Bern und Olten ist die Strecke nach einer Stellwerkstörung nur beschränkt befahrbar. Es ist mit Verspätungen zu rechnen."
        static let translated = "Between Bern and Olten the line is only partly open after a signal box fault. Expect delays."

        static func answer(now: Date) -> Kante_V1_PlanResponse {
            let minute = now.kanteSeconds / 60 * 60
            func at(_ m: Int) -> UInt32 {
                minute + UInt32(m * 60)
            }
            return .with {
                $0.journeys = [
                    journey("off", "IC1", at(35), at(91), platform: "6", off: true),
                    journey("notice", "IC8", at(42), at(98), platform: "7", notice: notice),
                    journey("plain", "IR16", at(65), at(137), platform: "4"),
                ]
            }
        }

        static let thun = AppPlace(
            id: "scene-thun",
            name: "Thun",
            coordinate: .init(latitude: 46.7548, longitude: 7.6296),
            kind: .stop
        )
        static let winterthur = AppPlace(
            id: "scene-winterthur",
            name: "Winterthur",
            coordinate: .init(latitude: 47.5003, longitude: 8.7238),
            kind: .stop
        )

        /// A walk, three trains and two changes, the same at every hour and without the engine: for a list under a finger (SantiagoUITests/SheetPullTests.swift).
        /// (The first walk is long: a busy Mac takes minutes for a test on it, and the trip goes on by the clock.)
        static func long(now: Date) -> Kante_V1_PlanResponse {
            let minute = now.kanteSeconds / 60 * 60
            func at(_ m: Int) -> UInt32 {
                minute + UInt32(m * 60)
            }
            let trains = [
                train("long-1", "IC81", (thun, "2", at(17)), (bern, "5", at(36))),
                train("long-2", "IC8", (bern, "7", at(43)), (zurich, "32", at(99))),
                train(
                    "long-3",
                    "S12",
                    (zurich, "43", at(107)),
                    (winterthur, "6", at(131)),
                    via: ["Zürich Stadelhofen", "Stettbach"]
                ),
            ]
            func walk(_ kind: Kante_V1_WalkKind, _ from: (AppPlace, Double), _ to: AppPlace, _ dep: Int,
                      _ arr: Int) -> Kante_V1_Leg
            {
                .with {
                    $0.walk = .with {
                        ($0.kind, $0.dep, $0.arr, $0.durationS, $0.distanceM) = (
                            kind,
                            at(dep),
                            at(arr),
                            Int32((arr - dep) * 60),
                            UInt32((arr - dep) * 70)
                        )
                        $0.from.pos = Kante_V1_Coord(CLLocationCoordinate2D(
                            latitude: from.0.coordinate.latitude - from.1,
                            longitude: from.0.coordinate.longitude
                        ))
                        $0.to.pos = Kante_V1_Coord(to.coordinate)
                    }
                }
            }
            return .with {
                $0.journeys = [.with {
                    ($0.id, $0.dep, $0.arr, $0.durationS, $0.transfers) = ("long", at(6), at(131), 125 * 60, 2)
                    $0.legs = [
                        walk(.access, (thun, 0.006), thun, 6, 16),
                        trains[0],
                        walk(.transfer, (bern, 0.001), bern, 36, 39),
                        trains[1],
                        walk(.transfer, (zurich, 0.001), zurich, 99, 103),
                        trains[2]
                    ]
                }]
            }
        }

        /// From platform 11 of Zürich HB down to 41/42, by the station's own ids: the way between them is the 3D model's, over three levels (docs/world-levels.md).
        static func levels(now: Date) -> Kante_V1_PlanResponse {
            let minute = now.kanteSeconds / 60 * 60, id = Station.id(uic: "8503000") ?? ""
            func at(_ m: Int) -> UInt32 {
                minute + UInt32(m * 60)
            }
            let from = AppPlace(
                id: id,
                name: "Zürich HB",
                coordinate: .init(latitude: 47.378913, longitude: 8.536575),
                kind: .stop
            )
            let to = AppPlace(
                id: id,
                name: "Zürich HB",
                coordinate: .init(latitude: 47.378823, longitude: 8.53876),
                kind: .stop
            )
            let change = Kante_V1_Leg.with {
                $0.walk = .with {
                    ($0.kind, $0.dep, $0.arr, $0.durationS, $0.distanceM) = (.transfer, at(66), at(71), 300, 330)
                    ($0.from.pos, $0.to.pos) = (Kante_V1_Coord(from.coordinate), Kante_V1_Coord(to.coordinate))
                }
            }
            return .with {
                $0.journeys = [.with {
                    ($0.id, $0.dep, $0.arr, $0.durationS, $0.transfers) = ("levels", at(10), at(101), 91 * 60, 1)
                    $0.legs = [
                        train("levels-1", "IC1", (bern, "7", at(10)), (from, "11", at(66))),
                        change,
                        train("levels-2", "S12", (to, "41/42", at(76)), (winterthur, "6", at(101)))
                    ]
                }]
            }
        }

        static let olten = AppPlace(
            id: "scene-olten",
            name: "Olten",
            coordinate: .init(latitude: 47.3520, longitude: 7.9077),
            kind: .stop
        )
        static let baden = AppPlace(
            id: "scene-baden",
            name: "Baden",
            coordinate: .init(latitude: 47.4764, longitude: 8.3077),
            kind: .stop
        )

        /// A walk, a train, a change that works at three stops, a train, a change with a walk, a train.
        static func ladder(now: Date, walksThere: Bool = true) -> Kante_V1_PlanResponse {
            let minute = now.kanteSeconds / 60 * 60
            func at(_ m: Int) -> UInt32 {
                minute + UInt32(m * 60)
            }
            func call(_ seq: Int, _ name: String, _ time: Int, arrives: Bool) -> Kante_V1_StopCall {
                .with {
                    ($0.seq, $0.quay.id, $0.quay.stationID, $0.quay.stationName) = (
                        UInt32(seq),
                        "scene:\(name)",
                        "scene-\(name)",
                        name
                    )
                    if arrives { ($0.arr, $0.aimedArr) = (at(time), at(time)) } else { ($0.dep, $0.aimedDep) = (
                        at(time),
                        at(time)
                    ) }
                }
            }
            func stop(
                _ name: String,
                _ off: (seq: Int, at: Int),
                _ on: (seq: Int, at: Int),
                planned: Bool = false,
                walk: Int32 = 0
            ) -> Kante_V1_ChangeStop {
                .with {
                    ($0.alight, $0.board, $0.planned, $0.walkS) = (
                        call(off.seq, name, off.at, arrives: true),
                        call(on.seq, name, on.at, arrives: false),
                        planned,
                        walk
                    )
                    $0.spareS = Int32((on.at - off.at) * 60) - walk
                }
            }
            func walk(_ kind: Kante_V1_WalkKind, _ p: AppPlace, _ dep: Int, _ arr: Int) -> Kante_V1_Leg {
                .with {
                    $0.walk = .with {
                        ($0.kind, $0.dep, $0.arr, $0.durationS, $0.distanceM) = (
                            kind,
                            at(dep),
                            at(arr),
                            Int32((arr - dep) * 60),
                            UInt32((arr - dep) * 70)
                        )
                        $0.from.pos = Kante_V1_Coord(CLLocationCoordinate2D(
                            latitude: p.coordinate.latitude - 0.002,
                            longitude: p.coordinate.longitude
                        ))
                        $0.to.pos = Kante_V1_Coord(p.coordinate)
                    }
                }
            }
            var first = train(
                "ladder-1",
                "RE12",
                (olten, "3", at(20)),
                (baden, "1", at(52)),
                via: ["Aarau", "Brugg AG", "Turgi"]
            )
            first.ride.headsign = "Wettingen"
            first.ride.changeStops = [
                stop("Brugg AG", (3, 40), (2, 50), walk: 120),
                stop("Turgi", (4, 45), (3, 44)),
                stop("Baden", (5, 52), (4, 57), planned: true)
            ]
            // (it comes from Brugg: its stops are counted from there)
            var second = train(
                "ladder-2",
                "S12",
                (baden, "1", at(57)),
                (zurich, "43", at(83)),
                via: ["Wettingen", "Dietikon"]
            )
            (second.ride.from.seq, second.ride.to.seq) = (4, 7)
            for i in second.ride.intermediate.indices { second.ride.intermediate[i].seq = UInt32(i + 5) }
            return .with {
                $0.journeys = [.with {
                    ($0.id, $0.dep, $0.arr, $0.durationS, $0.transfers) = (
                        "ladder",
                        at(walksThere ? 12 : 20),
                        at(131),
                        walksThere ? 119 * 60 : 111 * 60,
                        2
                    )
                    $0.legs = [walk(.access, olten, 12, 18), first, walk(.transfer, baden, 52, 52),
                               second, walk(.transfer, zurich, 83, 87),
                               train(
                                   "ladder-3",
                                   "IC81",
                                   (zurich, "7", at(95)),
                                   (winterthur, "6", at(131)),
                                   via: ["Zürich Oerlikon"]
                               )]
                    if !walksThere { $0.legs.removeFirst() }
                }]
            }
        }

        private static func train(
            _ id: String,
            _ line: String,
            _ from: (place: AppPlace, platform: String, dep: UInt32),
            _ to: (place: AppPlace, platform: String, arr: UInt32),
            via: [String] = [],
            off: Bool = false
        ) -> Kante_V1_Leg {
            func call(_ seq: Int, _ p: AppPlace, _ label: String, arr: UInt32? = nil,
                      dep: UInt32? = nil) -> Kante_V1_StopCall
            {
                .with {
                    $0.seq = UInt32(seq)
                    ($0.quay.id, $0.quay.stationID, $0.quay.stationName) = ("scene:\(p.id):\(label)", p.id, p.name)
                    ($0.quay.label, $0.quay.precision, $0.quay.pos) = (
                        label,
                        label.isEmpty ? .station : .edge,
                        Kante_V1_Coord(p.coordinate)
                    )
                    if let arr { ($0.arr, $0.aimedArr) = (arr, arr) }
                    if let dep { ($0.dep, $0.aimedDep) = (dep, dep) }
                }
            }
            let a = from.place.coordinate, b = to.place.coordinate
            return .with {
                $0.ride = .with {
                    ($0.line.name, $0.line.category, $0.line.mode, $0.line.operator) = (
                        line,
                        String(line.prefix { !$0.isNumber }),
                        .rail,
                        "SBB"
                    )
                    ($0.headsign, $0.tripID, $0.serviceDate, $0.cancelled) = (
                        to.place.name,
                        "scene-\(id)",
                        SwissTime.date(Date(kante: from.dep)),
                        off
                    )
                    ($0.from, $0.to) = (
                        call(1, from.place, from.platform, dep: from.dep),
                        call(via.count + 2, to.place, to.platform, arr: to.arr)
                    )
                    $0.intermediate = via.enumerated().map { i, name in // (evenly between the two)
                        let share = Double(i + 1) / Double(via.count + 1),
                            t = from.dep + UInt32(Double(to.arr - from.dep) * share)
                        let place = AppPlace(
                            id: "scene-\(name)",
                            name: name,
                            coordinate: .init(
                                latitude: a.latitude + (b.latitude - a.latitude) * share,
                                longitude: a.longitude + (b.longitude - a.longitude) * share
                            ),
                            kind: .stop
                        )
                        return call(i + 2, place, "", arr: t, dep: t)
                    }
                }
            }
        }

        private static func journey(
            _ id: String,
            _ line: String,
            _ dep: UInt32,
            _ arr: UInt32,
            platform: String,
            off: Bool = false,
            notice: String? = nil
        ) -> Kante_V1_Journey {
            .with {
                ($0.id, $0.dep, $0.arr, $0.durationS) = (id, dep, arr, Int32(arr - dep))
                $0.legs = [train(id, line, (bern, platform, dep), (zurich, "31", arr), off: off)]
                ($0.said.leave, $0.said.arrive) = (dep, arr)
                $0.said.rides = [.with { $0.cancelled = off }]
                if off { $0.alerts = [.with { ($0.kind, $0.severity, $0.leg, $0.text) = (
                    .cancelled,
                    .severe,
                    0,
                    "\(line) is cancelled"
                ) }] }
                if let notice { $0.alerts = [.with { ($0.kind, $0.severity, $0.text) = (.other, .warning, notice) }] }
            }
        }
    }

    /// Skis down before every journey: 18 minutes.
    private final class SceneAddon: TripAddon {
        func offers(now: Date) -> [TripOffer] {
            let line = ShownLine(category: "IC", number: "8", operator: "SBB")
            return [TripOffer(
                id: "ski-down",
                title: "Ski down to Furi",
                symbol: "figure.skiing.downhill",
                before: "About 18 min on skis, then ",
                lines: [line],
                after: " · arrive 14:05"
            ) {}]
        }
        func time(_ side: TripSide, of journey: Journey) -> Date? {
            side == .start ? journey.departure - 1080 : nil
        }
        func part(_ side: TripSide, of journey: Journey) -> TripPart? {
            side == .end ? nil : TripPart(
                id: "ski",
                symbol: "figure.skiing.downhill",
                title: "Ski down to Furi",
                detail: "With red · 1 lift",
                duration: "18 min",
                steps: [
                    .init(id: 0, kind: .lift, title: "Rothorn", what: "Gondola", detail: "6 min"),
                    .init(id: 1, kind: .way, grade: 2, title: "Riffelalp", what: "Red run", detail: "12 min"),
                ],
                place: (journey.departure - 1080, "Gornergrat")
            ) {}
        }
    }
#endif
