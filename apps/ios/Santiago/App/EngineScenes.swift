#if DEBUG
    import CoreLocation
    import Foundation
    import os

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
            // Without it: the map as it comes, and then at rest.
            for s in [2, 8] where app.kante.sides == nil {
                try? await Task.sleep(for: .seconds(s))
                print("BENCH without the engine: \(memory)")
            }
            guard let engine = app.kante.sides?.local else { return print("BENCH over: no engine in this build") }
            try? await Task.sleep(for: .seconds(2.5))
            print("BENCH not open yet: \(memory)")
            let start = ContinuousClock.now, server = KanteClient()
            while !engine.isReady,
                  ContinuousClock.now - start < .seconds(60) { try? await Task.sleep(for: .milliseconds(50)) }
            print("BENCH ready \(engine.isReady) after \(ms(since: start)) ms (it waits 3 s): \(memory)")
            func trip(_ t: (String, Double, Double, Double, Double)) -> Kante_V1_PlanRequest {
                .with {
                    $0.from = .with { $0.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: t.1, longitude: t.2)) }
                    $0.to = .with { $0.pos = Kante_V1_Coord(CLLocationCoordinate2D(latitude: t.3, longitude: t.4)) }
                    $0.options = app.settings.settings.planOptions
                }
            }
            for t in trips {
                let r = trip(t), name = t.0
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
                print("BENCH \(name): here \(hereMs) ms, server \(thereMs) ms, \(memory), \(said)")
            }
            try? await Task.sleep(for: .seconds(7))
            print("BENCH in a pause: \(memory)")
            // Nobody asks for a minute: it sleeps, and the next question wakes it.
            while engine.state == .open, ContinuousClock.now - start < .seconds(300) {
                guard (try? await Task.sleep(for: .milliseconds(200))) != nil else { return }
            }
            print("BENCH asleep (\(engine.state)): \(memory)")
            if let data = try? EngineTime.at(AppClock.shared.simS, trip(trips[0])).serializedData() {
                let t = ContinuousClock.now
                _ = await engine.ask("Plan", data, alone: true)
                print("BENCH awake again, first trip after \(ms(since: t)) ms: \(memory)")
            }
            await engine.isInFront(false)
            try? await Task.sleep(for: .seconds(1))
            print("BENCH closed: \(memory)")
            let again = ContinuousClock.now
            await engine.isInFront(true)
            while !engine.isReady, ms(since: again) < 30000 { try? await Task.sleep(for: .milliseconds(5)) }
            print("BENCH opened again (\(engine.isReady)) in \(ms(since: again)) ms: \(memory)")
            print("BENCH over")
        }

        private static func ms(since t: ContinuousClock
            .Instant) -> Int
        {
            Int((ContinuousClock.now - t) / .milliseconds(1))
        }
        /// What iOS counts, how much of it is for graphics (the map, mostly), the most there was so far, and what iOS still leaves it.
        private static var memory: String {
            var info = task_vm_info_data_t()
            var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
            let r = withUnsafeMutablePointer(to: &info) {
                $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) {
                    task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n)
                }
            }
            guard r == KERN_SUCCESS else { return "?" }
            func mb(_ v: some BinaryInteger) -> Int {
                Int(v) / 1_000_000
            }
            return "\(mb(info.phys_footprint)) MB (graphics \(mb(info.ledger_tag_graphics_footprint)), at most \(mb(info.ledger_phys_footprint_peak)), left \(mb(os_proc_available_memory())))"
        }
    }
#endif
