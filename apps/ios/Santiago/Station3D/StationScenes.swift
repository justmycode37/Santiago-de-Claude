#if DEBUG
    import CoreLocation

    /// The scenes of the 3D stations for `scripts/dev.sh shot` (App/DebugScene.swift). After a colon: "step=2", "floor=-1", "play", "eye", "floors", "half", "large",
    /// "close" (after six seconds), "words" (all that can stand under a coach), with commas between.
    enum StationScenes {
        static let all: [String: DebugScene.Run] = [
            // the whole station, to find your way in
            "station-bern": { app, how in
                if how == "bench" || how == "bench-rust-first" {
                    do {
                        let ran = try await benchmark(rustFirst: how == "bench-rust-first")
                        if !ran { print("BERN785 unavailable in this build") }
                    } catch { print("BERN785 failed \(error)") }
                    return
                }
                open(app, Station3DRequest(stationID: "8507000", explore: true), how)
            },
            "station-zurich": { app, how in
                open(
                    app,
                    Station3DRequest(stationID: "8503000", from: .entrance("Bahnhofplatz"), to: .platform(
                        uic: "8503000",
                        ref: "33"
                    ), explore: true),
                    how
                )
            },
            // a change of trains, with the train you take: station-walk[:how]
            "station-walk": { app, how in
                var board = train(
                    "IC 8",
                    "819",
                    to: "Brig",
                    from: ("8507000", "7", "A-D", "Bern"),
                    at: ("8507483", "1", "A-D", "Spiez"),
                    role: .board
                )
                board.board.key = "bern"
                board.board.walk = .platform(uic: "8507000", ref: "12")
                let alight = train(
                    "S3",
                    "15366",
                    to: "Bern",
                    from: ("8507006", "3", "", "Münsingen"),
                    at: ("8507000", "12", "A-C", "Bern"),
                    role: .alight
                )
                open(
                    app,
                    Station3DRequest(stationID: "8507000", from: .platform(uic: "8507000", ref: "12"), to: .platform(
                        uic: "8507000",
                        ref: "7"
                    ), board: board, alight: alight),
                    how
                )
            },
            // from a train to a tram at its stop
            "station-tram": { app, how in
                var tram = StationTrain(
                    id: "tram",
                    mode: .tram,
                    role: .board,
                    board: .init(uic: "8507000", ref: "", name: "Bern, Bahnhof"),
                    alight: .init(uic: "8590001", ref: "", name: "Bern, Helvetiaplatz")
                )
                (tram.line, tram.headsign) = ("6", "Worb Dorf")
                guard let m = try? await Station3DLoader.shared.model("bern"),
                      let s = m.stops.first(where: { $0.mode == "tram" && $0.ref == "D" }) else { return }
                let at = m.toCoordinate(s.xy)
                tram.board = .init(uic: s.uic, ref: s.ref, name: s.name, at: at, heading: 80)
                open(
                    app,
                    Station3DRequest(stationID: "8507000", from: .platform(uic: "8507000", ref: "7"), to: .platform(
                        uic: s.uic,
                        ref: s.ref,
                        at: at
                    ), board: tram),
                    how
                )
            },
            "station-firstperson": { app, how in
                app.settings.settings.firstPerson = true
                open(
                    app,
                    Station3DRequest(stationID: "8507000", from: .entrance("Neuengasse"), to: .platform(
                        uic: "8507000",
                        ref: "7"
                    ), explore: true),
                    how.isEmpty ? "step=1,eye" : how
                )
            },
            // a station known by its layout only
            "station-layout": { app, how in open(
                app,
                Station3DRequest(stationID: "8500016", to: .platform(uic: "8500016", ref: "1")),
                how
            ) },
            // station:<uic>
            "station": { app, uic in open(app, Station3DRequest(stationID: uic, explore: true), "") },
        ]

        static func benchmark(rustFirst: Bool) async throws -> Bool {
            #if canImport(KanteEngine) && (targetEnvironment(simulator) || BERN_BENCH)
                try await BernBenchmark.run(rustFirst: rustFirst)
                return true
            #else
                return false
            #endif
        }

        /// How the view starts, read by `Station3DScreen`.
        static var how: [String] = []
        static var showsFloors: Bool { how.contains("floors") }

        private static func open(_ app: AppModel, _ r: Station3DRequest, _ how: String) {
            self.how = how.split(separator: ",").map(String.init)
            UserDefaults.standard.removeObject(forKey: "santiago.station3d.card")
            app.open(.station3DWalk(r))
            if self.how.contains("close") { Task { try? await Task.sleep(for: .seconds(6)); app.station3D = nil } }
        }

        private static func train(
            _ line: String,
            _ number: String,
            to: String,
            from a: (String, String, String, String),
            at b: (String, String, String, String),
            role: StationTrain.Role
        ) -> StationTrain {
            var t = StationTrain(
                id: "\(line)|\(number)",
                mode: .train,
                role: role,
                board: .init(uic: a.0, ref: a.1, sectors: a.2, name: a.3),
                alight: .init(uic: b.0, ref: b.1, sectors: b.2, name: b.3)
            )
            (t.line, t.number, t.headsign, t.category) = (line, number, to, String(line.prefix { $0.isLetter }))
            t.operatorName = "Schweizerische Bundesbahnen SBB"
            let now = Date()
            t.day = SwissTime.date(now)
            t.departure = now.timeIntervalSince1970 + 720
            return t
        }

        static func start(_ store: Station3DStore, rest: (Station3DRest) -> Void) async {
            for x in how {
                if let r = Station3DRest(rawValue: x) { rest(r) }
                if x.hasPrefix("step="), let i = Int(x.dropFirst(5)) { store.controller?.go(to: i) }
                if x.hasPrefix("floor="), let f = Double(x.dropFirst(6)) { store.controller?.showFloor(f) }
                if x == "eye" { await store.controller?.setFirstPerson(true) }
                if x == "play" { store.play() }
                if x == "words" { store.showWords() }
            }
            how = []
        }
    }
#endif
