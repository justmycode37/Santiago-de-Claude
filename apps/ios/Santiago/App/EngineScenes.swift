#if DEBUG
    import CoreLocation
    import Foundation

    /// "engine-bench": trips asked of the engine in the app and of the server, one after the other. Printed are how long each took, whether both say the same, and
    /// how much memory the app has. (`-santiago.engine.url` with a server that offers its files; nothing else is done in the app meanwhile.)
    enum EngineScenes {
        static let all: [String: DebugScene.Run] = ["engine-bench": { app, _ in await bench(app) }]

        private static let trips: [(String, Double, Double, Double, Double)] = [
            ("Bern-Zurich", 46.949, 7.439, 47.378, 8.540), ("Bern-Zurich again", 46.949, 7.439, 47.378, 8.540), (
                "Bern-Thun",
                46.949,
                7.439,
                46.755,
                7.629
            ),
            ("Lausanne-Zermatt", 46.517, 6.629, 46.024, 7.748), ("Basel-Lugano", 47.547, 7.590, 46.005, 8.947), (
                "Uster-Adelboden",
                47.349,
                8.718,
                46.492,
                7.560
            ),
            ("Chur-Geneva", 46.853, 9.529, 46.210, 6.142), ("Olten-St. Moritz", 47.352, 7.908, 46.498, 9.846), (
                "Sion-Appenzell",
                46.227,
                7.359,
                47.331,
                9.410
            ),
            ("Scuol-La Chaux-de-Fonds", 46.797, 10.298, 47.098, 6.826),
        ]

        private static func bench(_ app: AppModel) async {
            guard let engine = app.kante.sides?.local else { return print("BENCH no engine in this build") }
            let start = ContinuousClock.now, server = KanteClient()
            while !engine.isReady,
                  ContinuousClock.now - start < .seconds(60) { try? await Task.sleep(for: .milliseconds(50)) }
            print("BENCH ready \(engine.isReady) after \(ms(since: start)) ms (it waits 3 s), \(megabytes) MB")
            for (name, a, b, c, d) in trips {
                let r = Kante_V1_PlanRequest.with {
                    $0.from = .with { $0.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: a, longitude: b)) }
                    $0.to = .with { $0.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: c, longitude: d)) }
                    $0.options = app.settings.settings.planOptions
                }
                guard let data = try? EngineTime.at(AppClock.shared.simS, r).serializedData() else { continue }
                var t = ContinuousClock.now
                let here = await engine.ask("Plan", data, alone: true), hereMs = ms(since: t)
                t = .now
                let there = try? await server.plan(r), thereMs = ms(since: t)
                var said = "no answer"
                if case .done(let d, _) = here, let p = try? Kante_V1_PlanResponse(serializedBytes: d) {
                    let mine = EngineLevels.put(right: p) { EngineLevels.put(&$0) }
                    said = "\(p.journeys.count) journeys, " +
                        (there
                            .map {
                                $0.journeys == mine
                                    .journeys ? "the same" :
                                    "ANOTHER ANSWER: \(mine.journeys.map { "\($0.dep)-\($0.arr)" }) \($0.journeys.map { "\($0.dep)-\($0.arr)" })"
                            } ?? "no server")
                }
                print("BENCH \(name): here \(hereMs) ms, server \(thereMs) ms, \(megabytes) MB, \(said)")
            }
            print("BENCH over")
        }

        private static func ms(since t: ContinuousClock
            .Instant) -> Int
        {
            Int((ContinuousClock.now - t) / .milliseconds(1))
        }
        private static var megabytes: Int { Int(WorldWatch.memory() / 1_000_000) }
    }
#endif
