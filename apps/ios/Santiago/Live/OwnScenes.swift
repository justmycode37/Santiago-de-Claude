#if DEBUG
    import CoreLocation
    import SwiftUI

    /// Scenes with a phone in a vehicle that goes: its fixes come once a second, as rough and as late as real ones, from where the vehicle really is, which is not where the engine has it (`OwnVehicle`).
    enum OwnScenes {
        /// What the scene knows, for its line in the log: which vehicle it is really, where, and what the app makes of it.
        /// (into the file of `-santiago.trace`, too)
        private static func say(_ s: String) {
            print("OWN \(s)")
            guard let path = UserDefaults.standard.string(forKey: "santiago.trace") else { return }
            if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(
                atPath: path,
                contents: nil
            ) }
            guard let file = FileHandle(forWritingAtPath: path) else { return }
            file.seekToEndOfFile()
            file.write(Data((s + "\n").utf8))
            try? file.close()
        }

        /// Without a journey: the map is open, and they go along with a train.
        static func free(_ app: AppModel, _ at: String) async {
            let n = at.split(separator: ",").compactMap { Double($0) }, place = CLLocationCoordinate2D(
                latitude: n.count > 1 ? n[0] : 46.9655,
                longitude: n.count > 1 ? n[1] : 7.4654
            )
            let zoom = n.count > 2 ? n[2] : 17, pitch = n.count > 3 ? n[3] : 0
            app.settings.settings.liveVehicles = true
            app.settings.settings.map3d = pitch > 0
            app.map.show(place, zoom: 14.2, animated: false)
            guard let live = await vehicles() else { return }
            // (recorded as Settings › Ride recording does: what the scene shows can be gone through again)
            if UserDefaults.standard.bool(forKey: "santiago.records") { RideRecorder.shared.start() }
            // (one that has a while to go to its next stop)
            var picked: MapVehicle?
            for _ in 0 ..< 240 where picked == nil {
                let now = live.engineNow()
                picked = live.vehicles
                    .filter { v in
                        v.hop.mode == .rail && !v.hop.standing && v.hop.way?.path != nil && now > v.hop.dep + 60 && v
                            .hop
                            .arr - now > 60 && LiveGeo.distM(
                                VehicleMotion.position(v.hop, at: now - late, paths: live.layout.bodies.paths),
                                place
                            ) < 4000
                    }
                    .min { $0.hop.arr > $1.hop.arr }
                if picked == nil { try? await Task.sleep(for: .milliseconds(500)) }
            }
            guard let v = picked else { say("no train here"); return }
            say("in \(v.line.label) to \(v.headsign), \(v.id), \(Int(v.make.length)) m")
            app.detent = .peek
            app.map.follow = .location
            await ride(app, live, v.id, OwnWay.of(v.hop), length: v.make.length) {
                live.vehicles.first { $0.id == v.id }?.hop
            } first: {
                app.map.setCamera(center: $0, zoom: zoom, pitch: pitch, duration: 0)
                app.map.follow = .location
            }
        }

        /// Followed: "share", "share:from>to" or "share:from>to:zoom" (as if fingers had brought the map so near). The ride of the journey that is always the same (`SceneTrip.long`) goes straight across the land; one between two stops goes where its train does.
        static func followed(_ app: AppModel, _ arg: String) async {
            let args = arg.split(separator: ":").map(String.init), share = args.first.flatMap(Double.init) ?? 0.3,
                trip = args.count > 1 ? args[1] : "long"
            await LiveScenes.start(app, trip)
            guard let tracking = LiveScenes.tracking, let live = await vehicles(), let t = tracking.trip,
                  let st = t.steps.first(where: { $0.kind == .ride }), let t0 = st.t0, let t1 = st.t1 else { return }
            EngineClock.ahead += t0 + (t1 - t0) * share - tracking.now
            guard let p = OwnPlan(t.rides[st.ride!], trip: nil, now: tracking.now) else { return }
            let way = OwnWay(mode: p.line.mode)
            way.take(OwnPlan.alone(await TrackWays.app.lay(OwnPlan.linked(p.hops))))
            say("on \(p.id)")
            if args.count > 2, let zoom = Double(args[2]) {
                Task {
                    try? await Task.sleep(for: .seconds(4))
                    tracking.camera.pretendPinch(to: zoom)
                }
            }
            await ride(app, live, p.id, way, length: 200) { nil } first: { _ in }
        }

        /// Milliseconds of the main thread a second, by what they go to, for all vehicles and for the journey's own.
        static func meter(_ app: AppModel) async {
            LiveVehiclesStore.crowd = 300
            app.settings.settings.liveVehicles = true
            guard let live = await vehicles() else { return }
            try? await Task.sleep(for: .seconds(35))
            for isAll in [true, false] {
                LiveVehiclesStore.crowd = isAll ? 300 : nil
                app.settings.settings.liveVehicles = isAll
                try? await Task.sleep(for: .seconds(isAll ? 1 : 12))
                _ = MapCost.take()
                let busy = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID), began = CACurrentMediaTime()
                try? await Task.sleep(for: .seconds(16))
                let took = CACurrentMediaTime() - began, spent = MapCost.take(),
                    all = Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - busy) / 1e6 / took
                say("METER \(live.vehicles.count) vehicles, main \(Int(all)) ms/s, " + spent
                    .sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.1f", $0.value * 1000 / took))" }
                    .joined(separator: ", "))
            }
        }

        private static let late = 40.0

        private static func vehicles() async -> LiveVehiclesStore? {
            for _ in 0 ..< 80 where LiveScenes.vehicles == nil { try? await Task.sleep(for: .milliseconds(100)) }
            return LiveScenes.vehicles
        }

        private static func ride(
            _ app: AppModel,
            _ live: LiveVehiclesStore,
            _ id: String,
            _ known: OwnWay,
            length: Double,
            more: () -> VehicleHop?,
            first: (CLLocationCoordinate2D) -> Void
        ) async {
            var way = known, n = 0, east = 3.0, north = -2.0, fastest = 0.0
            let seat = length * 0.3
            while !Task.isCancelled {
                if let hop = more() { way.take(hop) }
                let now = live.engineNow(), then = now - 0.6
                guard let s = way.timed(at: then - late), let before = way.timed(at: then - late - 1),
                      let p = way.point(at: s + seat), let q = way.point(at: s + seat + 5) else { return }
                east = east * 0.95 + .random(in: -1.2 ... 1.2); north = north * 0.95 + .random(in: -1.2 ... 1.2)
                let course = LiveGeo.bearing(p, q), v = s - before
                fastest = max(fastest, v)
                if n == 0 { first(p) }
                app.location.pretend(
                    CLLocation(
                        coordinate: LiveGeo.offset(p, east: east, north: north),
                        altitude: 540,
                        horizontalAccuracy: 6,
                        verticalAccuracy: 8,
                        course: v > 1 ? course : -1,
                        courseAccuracy: 5,
                        speed: v,
                        speedAccuracy: 0.5,
                        timestamp: Date().addingTimeInterval(-0.6 + (now - live.engineNow()))
                    ),
                    heading: course
                )
                if n % 3 == 0 {
                    let own = live.own, drawn = live.layout.shown[id].map { VehicleMotion.point(
                        $0.hop,
                        share: $0.f,
                        paths: live.layout.bodies.paths
                    ) }
                    let real = way.timed(at: now - late).flatMap { way.point(at: $0) }, dot = own.place(),
                        sits = way.timed(at: now - late).flatMap { way.point(at: $0 + seat) }
                    func off(_ a: CLLocationCoordinate2D?, _ b: CLLocationCoordinate2D?) -> String {
                        a.flatMap { a in
                            b.map { "\(Int(LiveGeo.distM(a, $0).rounded())) m" }
                        } ?? "-"
                    }
                    say(
                        "\(n) s: v \(Int(v)) m/s, own \(own.id == id ? "yes" : own.id ?? "no"), train off \(off(drawn, real)), dot off \(off(dot, sits)), seat \(Int(own.tracker.ride?.seatDrawn ?? 0)) of \(Int(seat)), late \(Int(own.tracker.ride?.late ?? 0)) s, the map's dot off \(off(app.map.here?.at, p)), camera \(off(LiveScenes.tracking?.camera.here()?.position, p))\(own.id == nil ? "; " + own.tracker.debugSaid : "")"
                    )
                }
                n += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private extension OwnWay {
        static func of(_ hop: VehicleHop) -> OwnWay {
            let way = OwnWay(mode: hop.mode)
            way.take(hop)
            return way
        }
    }
#endif
