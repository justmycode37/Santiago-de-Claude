#if DEBUG
    import CoreLocation
    import MapLibre
    import OSLog
    import os
    import QuartzCore
    import SwiftUI

    /// The world in the app's own map, for `dev.sh shot`: `world:46.5935,7.9091,14.2,60,180` (latitude, longitude, zoom, tilt, direction),
    /// `world-moved:…` and `world-back:…` see below, `world-meter:…` turns the map round once from there in 8 s and says what the frames took (take the picture after 25 s). It alone writes
    /// numbers on the map.
    enum WorldScenes {
        static let all: [String: DebugScene.Run] = [
            // Over the viaduct in Bern in a train, without a journey: `dot-bridge:46.9551,7.44251,17.6,61,310`; or `;walk` after that: under it, along the river.
            "dot-bridge": { app, at in
                let n = at.split(separator: ";"), walks = n.count > 1
                app.location.pretend(
                    CLLocation(coordinate: CLLocationCoordinate2D(latitude: 46.9551, longitude: 7.44251),
                               altitude: walks ? 505 : 544, horizontalAccuracy: 6, verticalAccuracy: 4,
                               course: walks ? 120 : 30, speed: walks ? 1.4 : 19, timestamp: Date()),
                    heading: walks ? 120 : 30
                )
                await show(app, n.first.map(String.init) ?? "46.9551,7.44251,17.6,61,310")
            },
            // On the S12 through the Limmattal, along its real way: `line-ride:47.42185,8.386,18,58,135`; `;-200` after that: it is that far before the middle of the map, and goes on. `;none`: only looked at.
            "line-ride": { app, at in await limmattal(app, at) },
            // Trains leave a station's level into their tunnel: `line-pit:47.3796,8.5363,18.1,56,288,zurich,-4`; `line-pit:in`: one comes in.
            "line-pit": { app, at in
                await limmattal(app, ";none")
                await level(app, at.isEmpty || at == "in" ? "47.3796,8.5363,18.1,56,288,zurich,-4" : at)
                let way = Polyline.decode(s12)
                app.map.add(VehicleLayer(source: ClimbingRide(
                    isRail: true,
                    over: at == "in" ? -80 : 15,
                    custom: at == "in" ? way.reversed() : way
                )))
            },
            "world": { app, at in await show(app, at) },
            // A station's level, as it is chosen there: `world-level:47.3779,8.5403,17.2,55,90,zurich,-2`. More levels after that: one after the other, each for so many seconds as the last number says (`…,-2,-1,none,6`).
            "world-level": { app, at in await level(app, at) },
            "world-level-satellite": { app, at in await level(app, at, .satellite) },
            "world-satellite": { app, at in await show(app, at, .satellite) },
            // The map 30 m further after it has come to rest: whether the names are there without a movement and with one (picture after 70 s).
            "world-moved": { app, at in
                await show(app, at)
                try? await Task.sleep(for: .seconds(60))
                let c = app.map.hostView().frame.center
                app.map.setCamera(
                    center: CLLocationCoordinate2D(latitude: c.latitude + 0.00027, longitude: c.longitude),
                    duration: 0.5
                )
            },
            // The first moment after another page was in front of the map and it slept (`MapModel.isAsleep`). It stays on the screen, as the app
            // stands still then for two minutes (picture after 100 s).
            "world-back": { app, at in
                await show(app, at)
                try? await Task.sleep(for: .seconds(60))
                app.map.isAway = true
                while !app.map.isAsleep { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(4))
                guard let ring = renderer(app)?.gpu.ring else { return }
                let slept = ring.frame
                app.map.isAway = false
                while ring.frame < slept + 1 { try? await Task.sleep(for: .milliseconds(1)) }
                DispatchQueue.main.async { CATransaction.flush(); Thread.sleep(forTimeInterval: 120) }
            },
            // The app begins on Now, and the map is opened after so many seconds: `world-open:46.948,7.447,15.5,50,0,6`. What there is in the first frame, and how long the
            // rest takes, is written on the map and in the log.
            "world-open": { app, at in await open(app, at) },
            // (the same, and the map moves on for 4 s from then on, some 300 points to the north and to the east and round by 20°)
            "world-open-moving": { app, at in await open(app, at, moves: true) },
            // 3D is left in the two ways there are, once all of it is there: `world-leave:46.948,7.447,15.5,50,0`. Zoomed out until the map hardly tilts any more, back again, and then by the button. A sixth number: the seconds it rests out there.
            "world-leave": { app, at in
                app.detent = .peek
                app.settings.settings.liveVehicles = false
                let c = camera(at)
                app.map.setCamera(center: c.center, zoom: c.zoom, heading: c.heading, pitch: c.pitch, duration: 0)
                for _ in 0 ..< 300
                    where renderer(app)
                    .map({ !$0.isWhole || $0.blend < 1 }) ?? true { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(1))
                WorldStages.reach("zooming out")
                app.map.setCamera(zoom: 12, duration: 1.5)
                try? await Task
                    .sleep(for: .seconds(1.5 +
                            (at.split(separator: ",").dropFirst(5).first.flatMap { Double($0) } ?? 2)))
                WorldStages.reach("zooming in")
                app.map.setCamera(zoom: c.zoom, duration: 1.5)
                try? await Task.sleep(for: .seconds(3.5))
                WorldStages.reach("3D off")
                app.map.in3D = false
            },
            // Now lies still while the world is made behind it: how many frames that gets, and how long the main thread stands still for them. In the log, second by second.
            "world-quiet": { app, _ in
                app.page = .now
                var said: [String] = []
                for _ in 0 ..< 8 {
                    let was = renderer(app)?.gpu.ring.frame ?? 0, ticks = await NowScroll.run(isStill: true)
                    said
                        .append(
                            "\((renderer(app)?.gpu.ring.frame ?? 0) - was) of the world, main: \(ticks)\(app.map.isAsleep ? ", asleep" : "")"
                        )
                }
                Logger(subsystem: "app.omniroute.santiago", category: "World")
                    .notice("QUIET \(said.joined(separator: " | "), privacy: .public)")
            },
            // Now is scrolled while the world is made behind it, and once more when that is long done: the frames of both, in the log.
            "world-behind": { app, _ in
                app.page = .now
                let first = await NowScroll.run()
                for _ in 0 ..< 300 where !app.map.isAsleep { try? await Task.sleep(for: .milliseconds(100)) }
                try? await Task.sleep(for: .seconds(2))
                let isMade = renderer(app)?.isBuilt == true, later = await NowScroll.run()
                Logger(subsystem: "app.omniroute.santiago", category: "World")
                    .notice(
                        "SCROLLED while made: \(first, privacy: .public); later: \(later, privacy: .public); built \(isMade)"
                    )
            },
            "world-meter": { app, at in await meter(app, at) },
            // (the same without the map's names, to see what they cost)
            "world-meter-bare": { app, at in
                NamePart.isOff = true
                await meter(app, at)
            },
            // The live vehicles there; and what they cost while the map turns round and while it stands, drawn by the map and by the world (picture after 60 s): a sixth number says how many there are.
            "world-traffic": { app, at in await show(app, at, isLive: true) },
            // The camera goes along with the live train, tram or other vehicle of a kind that is nearest to there and on its way: `world-ride:46.8364,9.5460,18,60,330,rail` (rail, tram, metro, rack, funicular; `-- -santiago.at 2026-12-28T17:30`
            // for a time at which one comes by).
            "world-ride": { app, at in
                // (first from further away: near the ground only what is in the picture is asked for)
                let c = camera(at)
                await show(app, "\(c.center.latitude),\(c.center.longitude),15,\(c.pitch),\(c.heading)", isLive: true)
                let kinds: [String: Kante_V1_Mode] = [
                    "rail": .rail,
                    "tram": .tram,
                    "metro": .metro,
                    "rack": .rack,
                    "funicular": .funicular
                ], mode = kinds[at.split(separator: ",").last.map(String.init) ?? ""] ?? .rail
                guard let store = LiveScenes.vehicles else { return }
                @MainActor func away(_ v: MapVehicle) -> Double {
                    store.coordinate(of: v.id).map { LiveGeo.distM(
                        $0,
                        c.center
                    ) } ?? .infinity
                }
                @MainActor func ride() -> MapVehicle? {
                    store.vehicles
                        .filter { $0.hop.mode == mode && !$0.hop.standing }.min { away($0) < away($1) }
                }
                for _ in 0 ..< 80 where ride() == nil { try? await Task.sleep(for: .milliseconds(250)) }
                guard let v = ride(), let there = store.coordinate(of: v.id) else { return }
                app.map.setCamera(center: there, zoom: c.zoom, heading: c.heading, pitch: c.pitch, duration: 0)
                try? await Task.sleep(for: .seconds(0.5))
                store.follow(v.id)
            },
            // The same for a film: from 10 s on it is pushed quickly to and fro four times, then laid flat and tilted again twice.
            "world-traffic-pan": { app, at in
                await show(app, at, isLive: true)
                try? await Task.sleep(for: .seconds(8))
                let c = camera(at)
                for i in 1 ... 8 {
                    app.map.setCamera(
                        center: LiveGeo.offset(c.center, east: i % 2 == 1 ? 250 : 0, north: i % 2 == 1 ? 60 : 0),
                        duration: 0.7
                    )
                    try? await Task.sleep(for: .seconds(0.9))
                }
                for i in 1 ... 4 {
                    app.map.setCamera(pitch: i % 2 == 1 ? 0 : c.pitch, duration: 0.8)
                    try? await Task.sleep(for: .seconds(2))
                }
            },
            // A made-up vehicle climbs and the camera goes along with it, with the numbers on the map: `world-climb:stoos,16` (the funicular, 700 m up in two minutes) or
            // `world-climb:goeschenen,16` (the railway through the Schöllenen gorge, 330 m up in five minutes, through tunnels). It stands for 15 s first; a third number: seconds that are over already.
            "world-climb": { app, at in await climb(app, at) },
            // A made-up bus stands on the slip road nearest to there that runs out beside a carriageway, so many metres (sixth number) before its lane has run out: `world-bus:46.4530,6.8970,18.8,60,150,60`.
            "world-bus": { app, at in
                let place = camera(at).center,
                    before = at.split(separator: ",").dropFirst(5).first.flatMap { Double($0) } ?? 60
                if let bus = SlipRide(nearest: place, before: before) { app.map.add(VehicleLayer(source: bus)) }
                await show(app, at)
            },
            // Many places in one start of the app, for pictures from outside: `world-tour:20;46.45258,6.89738,19,58,130,75;47.5566,7.6147,18.2,52,0,,dark`. Once all of a place is there, or after so many seconds, its number is in the
            // file `tour` in the app's temporary folder, and once that is taken away it goes on to the next one. A sixth number as in `world-bus`, `live` for the vehicles, `dark` as the last word.
            "world-tour": { app, at in await tour(app, at) },
            "world-traffic-meter": { app, at in await trafficMeter(app, at) },
            // What made-up vehicles cost, the same ones at the same places each time: to compare two builds. `world-fleet-meter:47.3785,8.5385,17,60,0,200,zurich,-1`: how many, then a station's level that is opened for the last part.
            // The map draws them, then the world, then the world with that level open; each time the map turns for 6 s, then rests for 6 s. In the log, category "Meter" (`FLEET …`), and on the map; takes up to two minutes.
            "world-fleet-meter": { app, at in await fleetMeter(app, at) },
            // Every cableway within 5 km of there has two cabins on its way, one up and one down, which stand still 35 % along it: `world-cabins:46.77,8.42,15,65,180,Titlis` (last: who runs them, for the right cabins, `_` for a space).
            // With `follow` after that the cabins go, and the camera goes along with the one nearest to there: `world-cabins:46.5568,7.8963,16,60,330,_,follow`.
            "world-cabins": { app, at in
                await show(app, at)
                await CablewayRopes.shared.load()
                guard let index = CablewayRopes.shared.index else { return }
                let c = camera(at), more = at.split(separator: ",").dropFirst(5), fleet = CabinFleet(
                    index,
                    round: c.center,
                    owner: more.first?.replacingOccurrences(of: "_", with: " ") ?? ""
                )
                app.map.add(VehicleLayer(source: fleet))
                guard more.dropFirst().first == "follow" else { return }
                fleet.goAlong(nearest: c.center)
                app.map.takeCamera(fleet) {}
                app.map.goAlong(zoom: c.zoom, by: fleet) { fleet.place() }
            },
            // The cableways within 5 km of there as the ski map has its lifts, every second one closed (what runs now is another thing each day): `world-lifts:45.99053,7.76402,15.8,60,60`.
            "world-lifts": { app, at in
                await show(app, at)
                await CablewayRopes.shared.load()
                guard let index = CablewayRopes.shared.index else { return }
                // (the ski map and the bike map have the same lifts, all of them open, and of two on one rope an open one is enough)
                OutdoorScenes.outdoors?.sports.forEach { $0.store.setOn(false) }
                app.map.add(LiftLines(index, round: camera(at).center))
            },
            // Whether MapLibre keeps its tiles while the world covers them: hides the flat map for 2 s and shows it again, by the zoom its
            // layers begin at as the app does, then by their visibility. What it loads and parses anew for that (picture after 20 s).
            "world-hide": { app, at in
                app.detent = .peek
                app.map.style = .standard
                let host = app.map.hostView()
                let c = camera(at)
                app.map.setCamera(center: c.center, zoom: c.zoom, heading: 0, pitch: 0, duration: 0)
                try? await Task.sleep(for: .seconds(8))
                func tried(_ hide: (Bool) -> Void) async -> String {
                    TileCount.now.withLock { $0 = [:] }
                    hide(true)
                    try? await Task.sleep(for: .seconds(2))
                    let gone = TileCount.now.withLock { n in defer { n = [:] }; return n }
                    hide(false)
                    try? await Task.sleep(for: .seconds(3))
                    return "hiding \(TileCount.text(gone))\nshowing \(TileCount.text(TileCount.now.withLock { $0 }))"
                }
                let first = TileCount.text(TileCount.now.withLock { $0 })
                let byZoom = await tried { (host.showsFlat, host.showsFlatNames) = (!$0, !$0) }
                let layers = host.view.map.style?.layers ?? [], were = layers.map(\.isVisible)
                let bySight = await tried { hides in
                    for (l, was) in zip(layers, were) { l.isVisible = was && !hides }
                }
                label(host)
                note.text = "at first \(first)\nBY ZOOM \(byZoom)\nBY VISIBILITY \(bySight)"
            },
        ]

        private static func level(_ app: AppModel, _ at: String, _ style: MapStyleChoice = .standard) async {
            var words = at.split(separator: ",").dropFirst(5).map(String.init)
            // (`…,baden,-1,live`: with the vehicles)
            let isLive = words.last == "live"
            if isLive { words.removeLast() }
            guard let key = words.first else { return }
            // (looked at straight from above: as the flat map has it)
            if camera(at).pitch == 0 { app.settings.settings.map3d = false }
            await show(app, at, style, isLive: isLive)
            // (by the button's own way: what it does is seen, and the signs of the level are there)
            let levels = app.map.levels, began = CACurrentMediaTime()
            while levels.scene?.key != key,
                  CACurrentMediaTime() - began < 60 { try? await Task.sleep(for: .milliseconds(100)) }
            guard let scene = levels.scene else { NSLog("NO LEVELS"); return }
            let m = scene.mesh
            NSLog(
                "LEVELS of %@: there after %.0f ms, street at %.2f m, %d KB, field %d x %d; %@",
                key,
                (CACurrentMediaTime() - began) * 1000,
                scene.sea,
                m.bytes / 1024,
                m.floors[0].field.width,
                m.floors[0].field.height,
                m.floors.map { "\($0.id): \($0.solid.count / 3)" }.joined(separator: ", ")
            )
            let some = words.dropFirst().map { Double($0) }, wait = words.count > 2 ? Double(words.last!) ?? 4 : 0
            for f in words.count > 2 ? Array(some.dropLast()) : Array(some) {
                levels.choose(f)
                try? await Task.sleep(for: .seconds(wait))
            }
        }

        private static func open(_ app: AppModel, _ at: String, moves: Bool = false) async {
            app.settings.settings.liveVehicles = false
            app.page = .now
            let c = camera(at), wait = at.split(separator: ",").dropFirst(5).first.flatMap { Double($0) } ?? 6
            app.map.setCamera(center: c.center, zoom: c.zoom, heading: c.heading, pitch: c.pitch, duration: 0)
            try? await Task.sleep(for: .seconds(wait))
            let host = app.map.hostView(), wasAsleep = app.map.isAsleep, stalls = Stalls(), began = CACurrentMediaTime()
            app.page = .map
            WorldStages.reach("map opened")
            if moves {
                let up = 300 / (512 * pow(2, c.zoom)) * 360
                app.map.setCamera(
                    center: CLLocationCoordinate2D(latitude: c.center.latitude + up * cos(
                        c.center.latitude * .pi / 180
                    ),
                    longitude: c.center.longitude + up),
                    heading: c.heading + 20,
                    duration: 4,
                    curve: .linear
                )
            }
            var came: [String] = [], isThere: Set<String> = []
            func look(_ what: String, _ now: Bool) {
                guard now, isThere.insert(what).inserted else { return }
                came.append("\(what) \(Int((CACurrentMediaTime() - began) * 1000)) ms")
            }
            // (the most there was while it came: of the app, as the system counts it, and of the graphics chip)
            var most = (app: 0, graphics: 0)
            while CACurrentMediaTime() - began < 20, isThere.count < 5 {
                if let r = renderer(app), !app.map.isAway {
                    most = (
                        max(most.app, Int(WorldWatch.memory() >> 20)),
                        max(most.graphics, r.gpu.device.currentAllocatedSize >> 20)
                    )
                    look("built", r.isBuilt)
                    look("3D begins", r.blend > 0)
                    look("3D alone", r.blend == 1)
                    look("own pictures", r.blend == 1 && r.context.ground?.pictures == .all)
                    look("all is there", r.blend == 1 && !r.context.feed.isBusy && r.parts.allSatisfy(\.isReady))
                }
                try? await Task.sleep(for: .milliseconds(4))
            }
            Logger(subsystem: "app.omniroute.santiago", category: "Stages")
                .notice("main thread after the tap: \(stalls.end(), privacy: .public)")
            label(host)
            note.text = "opened after \(wait) s, \(wasAsleep ? "asleep" : "awake")\n" + came.joined(separator: "\n")
            Logger(subsystem: "app.omniroute.santiago", category: "World")
                .notice(
                    "OPENED after \(wait) s, \(wasAsleep ? "asleep" : "awake", privacy: .public): \(came.joined(separator: ", "), privacy: .public); most \(most.app) MB, graphics \(most.graphics) MB"
                )
        }

        private static func meter(_ app: AppModel, _ at: String) async {
            await show(app, at)
            count(app)
            try? await Task.sleep(for: .seconds(6))
            guard let r = renderer(app) else { return }
            r.numbers.on = true
            _ = MapCost.take()
            NameCost.begin()
            let c = camera(at)
            for i in 1 ... 4 {
                app.map.setCamera(heading: c.heading + Double(i) * 90, duration: 2, curve: .linear)
                try? await Task.sleep(for: .seconds(2))
            }
            let n = r.numbers
            r.numbers.on = false
            clock?.invalidate()
            let names = NameCost.end()
            // (the map's own part on the main thread, a frame: names laid out, which are behind the land, signs moved)
            let own = MapCost.take(), frames = Double(max(1, n.cpu.count))
            func said(_ v: [Double]) -> String {
                [0.5, 0.95, 0.99].map { String(
                    format: "%.3f",
                    WorldNumbers.share(v, $0) * 1000
                ) }.joined(separator: " / ") + String(
                    format: " ms, mean %.3f",
                    v.reduce(0, +) / Double(max(1, v.count)) * 1000
                )
            }
            let written = "names " + said(names.map(\.busy)) + "\n  by the clock " + said(names.map(\.wall))
            note.text = text(n) + "\n" + written + "\n" + own.sorted { $0.value > $1.value }.prefix(6)
                .map { "\($0.key) " + String(
                    format: "%.2f",
                    $0.value / frames * 1000
                ) }.joined(separator: ", ")
        }

        /// Out of the lower station of Zürich HB and through the Limmattal: under a flyover into its tunnel.
        private static let s12 = "wmxtf[wutzaD_`Sl_iA}wGhch@k}Hryd@wgEhr_@cyAb{J_`BjnHmnB~sGa}BjbGitItvRudEv`La{DdjM_qDj~NmwB`{KksMjrv@ws@xqFcjBbwRcx@zwGm}Gpw`@a~Jn`k@mvFhbX{jEf~P__Wty}@etCdcMoeCzwNycAxxHyjA~xLmjD~oj@uoAtgPkrBftPqsHtlh@yfBlsQ}~@dcOsjCbam@mq@nlKaaAhgLacBjhOypCr|RweTndnAyvGvg_@esKbuk@qdOnf~@a`Odpz@cfTnojAgkv@balE}iUf`kAa`C~`OmwAj~Lmp@xnIko@dhOsM~nLjGlcMp`Ez~uA|lAzrj@vnCdi}@f`Fxd`BfeHbkkBlxCdg~@vmA|vXlkBxk]dh@t_SpBjeMuKn`K}YjpJyu@z}Og`B|}T}nIdqaAak\\|sxDqiAx{JmkAluHepAroGidBl}GqvD~iLshF|mLejFb{ImnDxxEw|BxhCibGlwFe~GrtEsaF`lCmiTxyJgcx@tn^}hJjqEivIvzEapIluFchHtwFqoHh_HmbH`vH_hEfkFenIvrLegqCxjiEqme@rjs@qiHhvLwsHbeOgwHtnRkjE`vLusDbjMql}CrryL}zLzbd@{qb@rkaBqxv@jd{CsyGf}UmuHldTweHh{OajKjkSm`MhdSq_Nd`Rsjk@xgq@etO``QipE`qEwuHj`Hm{H~nGumHllF_~LvaI}kIbsEalPnpHilTlsIeeQryIa~N~jJa~PloM"
        private static func limmattal(_ app: AppModel, _ at: String) async {
            // (another ride: `-- -santiago.path <a file with its way, precision 5>`)
            let path = UserDefaults.standard.string(forKey: "santiago.path").flatMap { try? String(
                contentsOfFile: $0,
                encoding: .utf8
            ) } ?? s12
            let n = at.split(separator: ";", omittingEmptySubsequences: false).map(String.init),
                line = LiveLine(Polyline.decode(path)), all = line.lengthKm
            var q = SceneTrip.levels(now: AppClock.now), ride = q.journeys[0].legs[2]
            (ride.ride.path, ride.ride.from.quay.pos, ride.ride.to.quay.pos) = (
                path,
                Kante_V1_Coord(line.points.first!),
                Kante_V1_Coord(line.points.last!)
            )
            (ride.ride.from.quay.label, ride.ride.to.quay.label) = ("41/42", "1")
            q.journeys[0].legs = [ride]
            (app.from, app.to) = (SceneTrip.zurich, SceneTrip.baden)
            await app.journeys.pretend(q, ago: 0)
            app.open(.journeys)
            guard n.last != "none", let metres = n.last.flatMap({ Double($0) }),
                  let km = line.project(camera(n[0]).center)?.km
            else {
                app.open(.journeyDetail("levels"))
                try? await Task.sleep(for: .seconds(2))
                if n[0] != "" { await show(app, n[0]) }
                return
            }
            for _ in 0 ..< 80
                where app.journeys.selected == nil || app.journeys
                .phase != .loaded { try? await Task.sleep(for: .milliseconds(250)) }
            if let j = app.journeys.selected { app.open(.tracking(j.id)) }
            for _ in 0 ..< 20 where LiveScenes.tracking?.trip == nil { try? await Task.sleep(for: .milliseconds(100)) }
            guard let tracking = LiveScenes.tracking, let step = tracking.trip?.steps.first(
                      where: { $0.kind == .ride }
                  ),
                  let t0 = step.t0, let t1 = step.t1 else { return }
            app.detent = .peek
            let from = km + metres / 1000, clock = tracking.now - EngineClock.ahead
            /// (as fast as a train there, by the clock of the timetable or not)
            func fix(_ km: Double, _ speed: Double) {
                guard let p = line.point(atShare: km / all) else { return }
                let to = line.point(atShare: min(1, km / all + 0.001)) ?? p, v = LocalFrame(p).metres(to)
                app.location.pretend(CLLocation(
                    coordinate: p,
                    altitude: 0,
                    horizontalAccuracy: 6,
                    verticalAccuracy: -1,
                    course: (atan2(v.x, v.y) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360),
                    speed: speed,
                    timestamp: Date()
                ))
            }
            for s in -60 ... 0 {
                EngineClock.ahead = t0 + (t1 - t0) * from / all + Double(s) - clock
                fix(from + Double(s) * 0.018, 18)
            }
            if n[0] != "" { await show(app, n[0]) }
            // (how often the flat map is drawn for it: `-- -santiago.goesOn 0.17`, points, for another measure)
            let host = app.map.hostView(), asked = UserDefaults.standard.double(forKey: "santiago.goesOn")
            if asked > 0 {
                MapHost.goesOn = asked
                label(host)
                Task { @MainActor in
                    while !Task.isCancelled {
                        let was = host.flowing?.frames ?? 0
                        try? await Task.sleep(for: .seconds(4))
                        note.text = "every \(asked) points: \(Double((host.flowing?.frames ?? 0) - was) / 4) draws a second"
                    }
                }
            }
            let began = Date()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                fix(from + max(0, Date().timeIntervalSince(began) - 8) * 0.018, 18)
            }
        }

        private static func climb(_ app: AppModel, _ at: String) async {
            let n = at.split(separator: ","), isRail = n.first == "goeschenen",
                zoom = n.dropFirst().first.flatMap { Double($0) } ?? 16
            let ride = ClimbingRide(isRail: isRail, over: n.dropFirst(2).first.flatMap { Double($0) } ?? 0),
                start = ride.place() ?? ride.start
            app.map.add(VehicleLayer(source: ride))
            await show(app, "\(start.latitude),\(start.longitude),\(zoom),45,0")
            count(app)
            app.map.takeCamera(ride) {}
            app.map.goAlong(zoom: zoom, by: ride) { ride.place() }
        }

        private static func tour(_ app: AppModel, _ at: String) async {
            let parts = at.split(separator: ";").map(String.init), seconds = parts.first.flatMap { Double($0) } ?? 20,
                file = FileManager.default.temporaryDirectory.appending(path: "tour")
            try? FileManager.default.removeItem(at: file)
            var hasBus = false
            for (n, place) in parts.dropFirst().enumerated() {
                let words = place.split(separator: ",", omittingEmptySubsequences: false)
                app.settings.settings.appearance = words.last == "dark" ? "dark" : "light"
                if !hasBus, words.count > 5, let before = Double(words[5]), let bus = SlipRide(
                    nearest: camera(place).center,
                    before: before
                ) {
                    app.map.add(VehicleLayer(source: bus))
                    hasBus = true
                }
                await show(app, place, isLive: words.contains("live"))
                try? await Task.sleep(for: .seconds(4))
                // (whole for two seconds on end)
                let began = CACurrentMediaTime()
                var calm = 0
                while calm < 10, CACurrentMediaTime() - began < seconds - 4 {
                    calm = renderer(app)?.isWhole == true ? calm + 1 : 0
                    try? await Task.sleep(for: .milliseconds(200))
                }
                try? Data("\(n)".utf8).write(to: file)
                while FileManager.default
                    .fileExists(atPath: file.path) { try? await Task.sleep(for: .milliseconds(200)) }
            }
        }

        private static func fleetMeter(_ app: AppModel, _ at: String) async {
            let words = at.split(separator: ",").dropFirst(5).map(String.init), c = camera(at)
            let fleet = VehicleFleet(round: c.center, count: words.first.flatMap { Int($0) } ?? 200, isReal: true)
            app.map.add(VehicleLayer(source: fleet))
            await show(app, at)
            label(app.map.hostView())
            note.frame.size.height = 220
            try? await Task.sleep(for: .seconds(18))
            guard let r = renderer(app) else { return }
            let log = Logger(subsystem: "app.omniroute.santiago", category: "Meter")
            var lines: [String] = []
            for part in ["MAP", "WORLD", "LEVEL"] {
                TrafficPart.isOff = part == "MAP"
                app.map.hostView().heightsChanged()
                if part == "LEVEL" {
                    guard words.count > 2, let level = Double(words[2]) else { continue }
                    let began = CACurrentMediaTime()
                    while app.map.levels.scene?.key != words[1], CACurrentMediaTime() - began < 60 {
                        try? await Task.sleep(for: .milliseconds(100))
                    }
                    app.map.levels.choose(level)
                    try? await Task.sleep(for: .seconds(3))
                }
                for isTurning in [true, false] {
                    app.map.setCamera(heading: c.heading, duration: 0)
                    fleet.restart()
                    try? await Task.sleep(for: .seconds(2))
                    r.numbers = WorldNumbers()
                    r.numbers.on = true
                    _ = MapCost.take()
                    let beat = Beat(), busy = Beat.work, began = CACurrentMediaTime()
                    for i in 1 ... 2 {
                        if isTurning { app.map.setCamera(
                            heading: c.heading + Double(i) * 180,
                            duration: 3,
                            curve: .linear
                        ) }
                        try? await Task.sleep(for: .seconds(3))
                    }
                    let all = (Beat.work - busy) * 1000, took = CACurrentMediaTime() - began, own = MapCost.take(),
                        n = r.numbers
                    beat.stop()
                    r.numbers.on = false
                    // (a layer notes each of its draws as a millisecond)
                    let draws = max(1, own["v draws", default: 0] * 1000)
                    func each(_ k: String) -> String {
                        String(format: "%.2f", own[k, default: 0] * 1000 / draws)
                    }
                    let line = String(
                        format: "%@ %@: main %.2f ms a tick (95 %%: %.2f), %.0f ms/s, %d ticks, %d world frames, world cpu %.2f gpu %.2f, ",
                        part, isTurning ? "turning" : "rest", WorldNumbers.share(beat.each, 0.5) * 1000,
                        WorldNumbers.share(beat.each, 0.95) * 1000, all / took, beat.each.count, n.cpu.count,
                        WorldNumbers.share(n.cpu, 0.5) * 1000, WorldNumbers.share(n.gpu, 0.5) * 1000
                    ) + "\(Int(draws)) draws, each: all \(each("v all")) place \(each("v place")) draw \(each("v draw")) order \(each("v order")) room \(each("v room")), \(each("v vehicles")) vehicles, painted \(each("v paints"))"
                    log.notice("FLEET \(line, privacy: .public)")
                    lines.append(line)
                    note.text = lines.joined(separator: "\n")
                }
            }
            log.notice("FLEET done")
        }
        /// What the main thread worked from one of the display's frames to the next, seconds.
        private final class Beat: NSObject {
            private(set) var each: [Double] = []
            private var last = Beat.work, link: CADisplayLink?
            static var work: Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }
            override init() {
                super.init()
                link = CADisplayLink(target: self, selector: #selector(tick))
                link?.add(to: .main, forMode: .common)
            }
            @objc private func tick() {
                let now = Beat.work
                each.append(now - last)
                last = now
            }
            func stop() {
                link?.invalidate()
            }
        }

        private static func trafficMeter(_ app: AppModel, _ at: String) async {
            LiveVehiclesStore.crowd = at.split(separator: ",").dropFirst(5).first.flatMap { Int($0) }
            await show(app, at, isLive: true)
            label(app.map.hostView())
            note.frame.size.height = 300
            for _ in 0 ..< 40
                where LiveScenes.vehicles?.vehicles.isEmpty != false { try? await Task.sleep(for: .milliseconds(250)) }
            try? await Task.sleep(for: .seconds(12))
            guard let r = renderer(app) else { return }
            let c = camera(at)
            var lines: [String] = []
            for isOff in [true, false] {
                TrafficPart.isOff = isOff
                app.map.hostView().heightsChanged()
                try? await Task.sleep(for: .seconds(1.5))
                for isTurning in [true, false] {
                    r.numbers = WorldNumbers()
                    r.numbers.on = true
                    _ = MapCost.take()
                    let busy = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), began = CACurrentMediaTime()
                    for i in 1 ... 2 {
                        if isTurning { app.map.setCamera(
                            heading: c.heading + Double(i) * 180,
                            duration: 3,
                            curve: .linear
                        ) }
                        try? await Task.sleep(for: .seconds(3))
                    }
                    let n = r.numbers, took = CACurrentMediaTime() - began, own = MapCost.take(), frames = Double(max(
                        1,
                        n.cpu.count
                    ))
                    r.numbers.on = false
                    let all = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - busy) / 1e6
                    func share(_ v: [Double]) -> String {
                        [0.5, 0.95].map { String(
                            format: "%.1f",
                            WorldNumbers.share(v, $0) * 1000
                        ) }.joined(separator: "/")
                    }
                    lines
                        .append("\(isOff ? "MAP" : "WORLD") \(isTurning ? "turning" : "at rest") \(n.cpu.count) frames, at most \(n.calls) draws and \(n.triangles / 1000)k triangles, in " +
                            String(
                                format: "%.1f s, main %.0f ms a second",
                                took,
                                all / took
                            )
                            + (isTurning ? String(format: ", %.2f a frame", all / frames) : "") + "\n  gpu \(share(n.gpu)) world cpu \(share(n.cpu)) ms, "
                            + own.filter { $0.key.hasPrefix("v ") || $0.key == "render" }.sorted { $0.key < $1.key }
                            .map { "\($0.key) " + String(
                                format: "%.0f",
                                $0.value * 1000 / took
                            ) }.joined(separator: ", ") + " ms/s")
                }
            }
            note.text = "\(LiveScenes.vehicles?.vehicles.count ?? 0) vehicles known\n" + lines.joined(separator: "\n")
        }

        private static func text(_ n: WorldNumbers) -> String {
            func ms(_ v: [Double], _ p: Double) -> String {
                String(format: "%.1f", WorldNumbers.share(v, p) * 1000)
            }
            func three(_ v: [Double]) -> String {
                [0.5, 0.95, 0.99].map { ms(v, $0) }.joined(separator: " / ")
            }
            let late = Double(n.intervals.count { $0 > 1.5 / 60 }) / Double(max(1, n.intervals.count)) * 100
            let lines = [
                "\(n.cpu.count) frames, " + String(format: "%.1f", late) + " % late (half, 95 %, 99 % under …)",
                "interval " + three(n.intervals) + " ms",
                "world on main " + three(n.cpu) + " ms",
                "gpu, map and world " + three(n.gpu) + " ms",
                "at most \(n.calls) draws, \(n.triangles / 1000)k triangles"
            ]
            return lines.joined(separator: "\n")
        }

        private static func label(_ host: MapHost) {
            note.frame = CGRect(x: 12, y: 114, width: 330, height: 150)
            note.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
            note.numberOfLines = 0
            note.textColor = .label
            note.backgroundColor = .systemBackground.withAlphaComponent(0.7)
            host.view.addSubview(note)
        }

        private static func camera(_ s: String)
            -> (center: CLLocationCoordinate2D, zoom: Double, pitch: Double, heading: Double)
        {
            let n = s.split(separator: ",").compactMap { Double($0) }
            func at(_ i: Int, _ other: Double) -> Double {
                n.indices.contains(i) ? n[i] : other
            }
            return (
                CLLocationCoordinate2D(latitude: at(0, 46.5935), longitude: at(1, 7.9091)),
                at(2, 14.2),
                at(3, 60),
                at(4, 180)
            )
        }

        private static func renderer(_ app: AppModel) -> WorldRenderer? {
            (app.map.hostView().world as? WorldMap)?
                .renderer
        }

        private static let note = UILabel()
        private static var clock: Timer?

        private static func show(
            _ app: AppModel,
            _ at: String,
            _ style: MapStyleChoice = .standard,
            isLive: Bool = false
        ) async {
            app.detent = .peek
            app.settings.settings.liveVehicles = isLive
            app.map.style = style
            let host = app.map.hostView()
            let c = camera(at)
            if host.world == nil { host.world = WorldMap(host, device: MTLCreateSystemDefaultDevice()) }
            host.debugTilt(c.pitch, at: c.zoom)
            app.map.setCamera(center: c.center, zoom: c.zoom, heading: c.heading, pitch: 0, duration: 0)
            try? await Task.sleep(for: .seconds(1.5))
            app.map.setCamera(pitch: c.pitch, duration: 0.8)
        }

        /// What the world does, twice a second, written on the map.
        private static func count(_ app: AppModel) {
            label(app.map.hostView())
            clock = .scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in MainActor.assumeIsolated {
                guard let r = renderer(app) else { note.text = "no renderer"; return }
                guard let f = r.frame else {
                    note
                        .text =
                        "no frame yet: \(r.camera == nil ? "not asked for one" : "asked, tilt \(Int(r.camera?.pitch ?? 0))"), \(r.isBuilt ? "built" : "building")\n" +
                        r.troubles.joined(separator: "\n").prefix(400)
                    return
                }
                let c = r.context, counts = c.feed.counts
                var lines = [String(
                    format: "blend %.2f  z %.2f  %.0f°  plane %.0f m  raised %.0f",
                    r.blend,
                    f.zoom,
                    f.pitch,
                    f.shift,
                    r.raised
                )]
                lines.append(String(
                    format: "%d k triangles  main %.2f ms  gpu %.1f ms",
                    c.triangles / 1000,
                    r.cpu * 1000,
                    r.gpu.ring.gpuTime * 1000
                ))
                lines
                    .append(
                        "step \(r.budget.step)  lost \(r.gpu.ring.failures)  tiles \(counts.disk) + \(counts.network)"
                    )
                lines += r.troubles.map { String($0.prefix(200)) }
                note.text = lines.joined(separator: "\n")
            } }
        }
    }

    /// The lines of the ski map's lifts (`SportMapLayer`), where the cableways are.
    private final class LiftLines: MapLayer {
        private let open: [[CLLocationCoordinate2D]], closed: [[CLLocationCoordinate2D]]
        init(_ index: CablewayIndex, round c: CLLocationCoordinate2D) {
            let all = index.near(c, 5000).filter { index.file.lines[$0].kind != .goods }
                .compactMap { i in index.ropes[i].map { r in r.spots.map { r.frame.place($0.p) } } }
            (open, closed) = (
                all.indices.filter { $0 % 2 == 0 }.map { all[$0] },
                all.indices.filter { $0 % 2 == 1 }.map { all[$0] }
            )
        }
        func attach(to surface: MapSurface) {
            surface.setShapes([false, true].map { isClosed in
                MapShape(
                    id: "lifts\(isClosed)",
                    geometry: .lines(isClosed ? closed : open),
                    stroke: .gray,
                    width: .init([(10, 0.8), (15, 2)]),
                    alpha: isClosed ? 0.3 : 1,
                    band: .lines,
                    on: .rope,
                    isClosed: isClosed,
                    order: 20
                )
            })
        }
    }

    /// Cabins that are always at the same place, for pictures of what hangs on the ropes. They go by a straight line from station to station, as some do in the timetable.
    private final class CabinFleet: VehicleSource {
        let vehicles: [MapVehicle], layout = VehicleLayout()
        let isStale = false, openVehicle: String? = nil, showsAtAnyZoom = false
        private var followed: MapVehicle?, began = Date()
        var focusedVehicle: String? { followed?.id }

        init(_ index: CablewayIndex, round middle: CLLocationCoordinate2D, owner: String) {
            let makes = VehicleMakes(roster: { VehicleRoster.shared })
            vehicles = index.near(middle, 5000).flatMap { i -> [MapVehicle] in
                let l = index.file.lines[i]
                guard l.kind != .drag, l.kind != .goods, let r = index.ropes[i] else { return [] }
                let ends = [r.frame.place(r.spots[0].p), r.frame.place(r.spots[r.spots.count - 1].p)],
                    speed = l.kind == .tram ? 9.0 : 5.5, category = l.kind == .tram ? "PB" : l.kind == .chair ? "SL" : "GB"
                return [ends, ends.reversed()].enumerated().map { n, way in
                    let long = LiveGeo.distM(way[0], way[1]), path = HopWayData(
                        path: Polyline.encode(way, precision: Polyline.hopPrecision),
                        motion: HopMotion(accel: 0.5, brake: 0.5, cruise: speed, lenM: long)
                    ), id = "cabin\(i).\(n)"
                    let hop = VehicleHop(
                        from: way[0],
                        to: way[1],
                        dep: -0.35 * long / speed,
                        arr: 0.65 * long / speed,
                        nextSeq: 1,
                        frac: 0.35,
                        t: 0,
                        way: path,
                        mode: .cableway
                    )
                    return MapVehicle(
                        id: id,
                        hop: hop,
                        make: makes
                            .of(mode: .cableway, category: category, operator: owner, name: category, near: middle,
                                trip: id),
                        line: ShownLine(category: category, number: ""),
                        headsign: l.name
                    )
                }
            }
        }
        /// From now on they go, and one of them is followed.
        func goAlong(nearest c: CLLocationCoordinate2D) {
            func away(_ v: MapVehicle) -> Double {
                let a = v.hop.from, d = LiveGeo.xy(v.hop.to, from: a)
                return LiveGeo.distM(LiveGeo.offset(a, east: d.x * 0.35, north: d.y * 0.35), c)
            }
            (followed, began) = (vehicles.min { away($0) < away($1) }, Date())
        }
        func place() -> CLLocationCoordinate2D? {
            guard let followed else { return nil }
            layout.step(one: followed, at: engineNow(), clock: CACurrentMediaTime())
            return layout.middle(of: followed)
        }
        func engineNow() -> Double {
            followed.map { min($0.hop.arr - 0.5, Date().timeIntervalSince(began)) } ?? 0
        }
        func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] {
            []
        }
        func vehicleTapped(_ id: String) {}
    }

    /// One vehicle on a real way that climbs, for `world-climb`.
    private final class ClimbingRide: VehicleSource {
        let vehicles: [MapVehicle], layout = VehicleLayout(), start: CLLocationCoordinate2D
        let isStale = false, openVehicle: String? = nil, showsAtAnyZoom = true
        var focusedVehicle: String? { vehicles[0].id }
        private let began = Date(), over: Double, last: Double
        private static let zero = 1000.0

        init(isRail: Bool, over: Double, custom: [CLLocationCoordinate2D]? = nil) {
            let path = isRail
                ? "axs{G_ims@y@sEI[We@][[I[Ao@Hm@NcC`Aq@^u@p@g@t@c@x@]`Ao@pBUf@o@v@c@XUJu@Nm@?i@KcBo@e@Gg@AmC^iHtAw@TURW^Wj@g@z@YVaFhDc@b@gEnDm@hAYx@]`CWbAg@|@_DbDy@lBu@p@_Aj@gAb@aEViEAwAXiBr@wAv@Y\\Sh@W`@gAV{@^YRyCxCUHg@CyAg@eDqDQKaAQeAc@_AcAo@eBk@_AgEcE{AgAW]y@cB}AyDa@{@U_@QK]Oa@E_BT_@?WEsBq@}A_@yCe@]Cs@By@?c@G"
                : "ktv}G{_|s@eVyHiKmDi@MmCaAuBk@_KoD_JwC"
            // (both are kept from the top down)
            let points = custom ?? Array(EncodedPath(path).line.points.reversed()),
                metres = LiveLine(points).lengthKm * 1000, speed = isRail ? 12.0 : 10.0
            var line = Kante_V1_Line()
            (line.mode, line.category, line.name) = (
                isRail ? .rail : .funicular,
                isRail ? "R" : "FUN",
                isRail ? "R44" : ""
            )
            let motion = HopMotion(accel: 1, brake: 1, cruise: speed, lenM: metres), dep = Self.zero + 15
            var hop = VehicleHop(
                from: points[0],
                to: points[points.count - 1],
                dep: dep,
                arr: dep + metres / speed + speed,
                nextSeq: 2,
                frac: 0,
                t: Self.zero,
                way: HopWayData(path: Polyline.encode(points, precision: 5), motion: motion),
                point: nil,
                onward: nil,
                mode: line.mode
            )
            hop.lineName = line.name
            vehicles = [MapVehicle(
                id: "climb",
                hop: hop,
                make: .of(
                    mode: line.mode,
                    category: line.category,
                    operator: isRail ? "Matterhorn Gotthard Bahn" : "Stoosbahnen",
                    name: line.name
                ),
                line: ShownLine(line, to: ""),
                headsign: "",
                live: true,
                extra: false
            )]
            (start, self.over, last) = (
                points[0],
                over < 0 ? metres / speed + over : over,
                dep + metres / speed + speed - 0.5
            )
            Task { [layout] in layout.tunnels = await RailTunnels.load() }
        }

        func place() -> CLLocationCoordinate2D? {
            layout.step(one: vehicles[0], at: engineNow(), clock: CACurrentMediaTime())
            return layout.middle(of: vehicles[0])
        }
        func engineNow() -> Double {
            min(last, Self.zero + over + Date().timeIntervalSince(began))
        }
        func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] {
            []
        }
        func vehicleTapped(_ id: String) {}
    }

    /// A bus that stands on a slip road, for `world-bus`.
    private final class SlipRide: VehicleSource {
        let vehicles: [MapVehicle], layout = VehicleLayout()
        let isStale = false, openVehicle: String? = nil, showsAtAnyZoom = true
        var focusedVehicle: String? { nil }
        private let now: Double

        init?(nearest place: CLLocationCoordinate2D, before: Double) {
            guard let file = BridgeFile.app() else { return nil }
            let index = BridgeIndex(file)
            // (each as one drives down it, its lane last)
            let all = index.led.values
                .map { l in let p = l.points.map { BridgeFile.place($0) }; return l.lanes.y > 0 ? p : p.reversed() }
            guard let points = all.min(by: { a, b in a.map { LiveGeo.distM($0, place) }.min()! < b.map { LiveGeo.distM(
                $0,
                place
            ) }.min()! }) else { return nil }
            let metres = LiveLine(points).lengthKm * 1000, speed = 8.0
            var line = Kante_V1_Line()
            (line.mode, line.category, line.name) = (.bus, "B", "1")
            var hop = VehicleHop(
                from: points[0],
                to: points[points.count - 1],
                dep: 0,
                arr: metres / speed + speed,
                nextSeq: 2,
                frac: 0,
                t: 0,
                way: HopWayData(
                    path: Polyline.encode(points, precision: Polyline.hopPrecision),
                    motion: HopMotion(accel: 1, brake: 1, cruise: speed, lenM: metres)
                ),
                point: nil,
                onward: nil,
                mode: .bus
            )
            hop.lineName = line.name
            vehicles = [MapVehicle(
                id: "slip",
                hop: hop,
                make: .of(mode: .bus, category: "B", operator: "PostAuto AG", name: "1"),
                line: ShownLine(line, to: ""),
                headsign: "",
                live: true,
                extra: false
            )]
            now = max(0, metres - before) / speed + speed / 2
        }
        func engineNow() -> Double {
            now
        }
        func sectors(at edge: CLLocationCoordinate2D) -> [(letter: String, coordinate: CLLocationCoordinate2D)] {
            []
        }
        func vehicleTapped(_ id: String) {}
    }

    /// What MapLibre does with its tiles.
    nonisolated enum TileCount {
        static let now = OSAllocatedUnfairLock(initialState: [Int: Int]())
        static func text(_ n: [Int: Int]) -> String {
            func of(_ o: MLNTileOperation...) -> Int {
                o.reduce(0) { $0 + (n[$1.rawValue] ?? 0) }
            }
            return "asked \(of(.requestedFromCache, .requestedFromNetwork)) loaded \(of(.loadFromCache, .loadFromNetwork)) parsed \(of(.endParse)) cancelled \(of(.cancelled))"
        }
    }

    /// The times the main thread missed 50 ms or more, from now on.
    private final class Stalls: NSObject {
        private let began = CACurrentMediaTime()
        private var link: CADisplayLink?, last = CACurrentMediaTime(), all: [String] = []
        override init() {
            super.init()
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
        @objc private func tick() {
            let now = CACurrentMediaTime()
            if now - last >= 0.05 { all.append("\(Int((last - began) * 1000))–\(Int((now - began) * 1000)) ms") }
            last = now
        }
        func end() -> String {
            link?.invalidate()
            return all.isEmpty ? "never still" : all.joined(separator: ", ")
        }
    }

    /// Scrolls the page in front for four seconds as a finger does: UIKit's run loop is in its own mode meanwhile, and what the map hears of it is what it hears then.
    private final class NowScroll: NSObject {
        private let page: UIScrollView, top: CGFloat
        private var last: CFTimeInterval?, began = CACurrentMediaTime(), steps: [Double] = [], due = 1 / 60.0
        private let isStill: Bool
        private init(_ page: UIScrollView, isStill: Bool) {
            (self.page, top, self.isStill) = (
                page,
                page.contentOffset.y,
                isStill
            )
        }

        /// - Parameter isStill: no finger, one second: only the frames are counted
        /// - Returns: frames, how many came late (half a frame or more), and the longest
        static func run(isStill: Bool = false) async -> String {
            func all(_ v: UIView) -> [UIScrollView] {
                v.isHidden ? [] : [v as? UIScrollView].compactMap { $0 } + v
                    .subviews.flatMap(all)
            }
            let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            guard let page = window.map(all)?
                .max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height })
            else { return "no page" }
            let s = NowScroll(page, isStill: isStill), link = CADisplayLink(target: s, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            if isStill { try? await Task.sleep(for: .seconds(1)) } else { await withCheckedContinuation { done in
                // (not from within the main queue: it would stand still for as long)
                CFRunLoopPerformBlock(CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue) {
                    CFRunLoopRunInMode(CFRunLoopMode(RunLoop.Mode.tracking.rawValue as CFString), 4, false)
                    done.resume()
                }
                CFRunLoopWakeUp(CFRunLoopGetMain())
            } }
            link.invalidate()
            if !isStill { page.contentOffset.y = s.top }
            let late = s.steps.filter { $0 > s.due * 1.5 }.count
            return "\(s.steps.count) frames, \(late) late, longest \(Int((s.steps.max() ?? 0) * 1000)) ms"
        }
        @objc private func tick(_ l: CADisplayLink) {
            if let last { steps.append(l.timestamp - last) }
            (last, due) = (l.timestamp, l.duration)
            if !isStill { page.contentOffset.y = top + 300 * (1 - cos((CACurrentMediaTime() - began) * 2.5)) }
        }
    }
#endif
