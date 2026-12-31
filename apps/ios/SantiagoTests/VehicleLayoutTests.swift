// LOGIC_TEST
import CoreLocation
import Testing
@testable import Santiago

struct VehicleLayoutTests {
    init() throws {
        try RulesDoor.open()
    }

    private let zero = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)
    private func at(_ e: Double, _ n: Double = 0) -> CLLocationCoordinate2D {
        LiveGeo.offset(zero, east: e, north: n)
    }
    private func way(_ pts: CLLocationCoordinate2D...) -> HopWayData {
        HopWayData(path: Polyline.encode(
            pts,
            precision: Polyline.hopPrecision
        ))
    }
    private func east(_ c: CLLocationCoordinate2D) -> Double {
        LiveGeo.xy(c, from: zero).x
    }

    private func tram(_ id: String, _ hop: VehicleHop, name: String = "9") -> MapVehicle {
        MapVehicle(
            id: id,
            hop: hop,
            make: .of(mode: .tram, category: "T", operator: "", name: name),
            line: ShownLine(category: "T", number: name),
            headsign: ""
        )
    }

    @Test(arguments: [
        ("Basler Verkehrs-Betriebe", "3", 7, 42.86), ("Basler Verkehrs-Betriebe", "15", 5, 31.63), (
            "Städtische Verkehrsbetriebe Bern",
            "6",
            7,
            42.5
        ),
        ("BERNMOBIL", "9", 7, 41.45), ("Verkehrsbetriebe Zürich", "10", 5, 36), (
            "Verkehrsbetriebe Zürich INFO+",
            "11",
            7,
            42.86
        ),
        ("Transports Publics Genevois", "14", 6, 44), ("Baselland Transport", "10", 6, 44.89), ("BLT", "19", 7, 44.18),
        (
            "Other",
            "15",
            5,
            41
        ),
    ]) func tramsAreAsLongAsTheirOperatorsSay(op: String, line: String, parts: Int, length: Double) {
        let m = VehicleMake.of(mode: .tram, category: "T", operator: op, name: line)
        #expect(m.parts.count == parts)
        #expect(abs(m.length - length) < 0.001)
    }

    @Test func longDistanceTrainsAreLong() {
        #expect(VehicleMake.of(mode: .rail, category: "IC", operator: "SBB", name: "IC 1").parts.count == 12)
        #expect(VehicleMake.of(mode: .rail, category: "S", operator: "SBB", name: "S3").parts.count == 4)
        #expect(VehicleMake.of(mode: .bus, category: "B", operator: "PostAuto AG", name: "100").parts == [12])
        #expect(VehicleMake.of(
            mode: .metro,
            category: "M",
            operator: "Transports publics de la région lausannoise",
            name: "m2"
        ).parts.count == 2)
    }

    @Test(arguments: [-1.0, 1.0]) func aBodyLiesRoundTheCornerTheSameWhicheverHopItIsOn(dir: Double) throws {
        let a = at(-80 * dir), b = at(0), d = at(0, 80 * dir), bodies = VehicleBodies()
        let on = OnwardHop(nextSeq: 3, to: d, dep: 75, arr: 135, way: way(b, d))
        let inbound = VehicleHop(from: a, to: b, dep: 0, arr: 60, nextSeq: 2, way: way(a, b), onward: on, mode: .tram)
        let dwell = VehicleHop(from: b, to: b, dep: 75, arr: 60, nextSeq: 2, onward: on, mode: .tram)
        let outward = VehicleHop(from: b, to: d, dep: 75, arr: 135, nextSeq: 3, way: way(b, d), mode: .tram)
        func ends(_ v: VehicleHop, _ f: Double,
                  _ before: VehicleHop?) throws -> (CLLocationCoordinate2D, CLLocationCoordinate2D)
        {
            let l = try #require(bodies.body(v, share: f, length: 42, before: before))
            return (l[0], l[l.count - 1])
        }
        func same() throws -> [(CLLocationCoordinate2D, CLLocationCoordinate2D)] {
            [
                try ends(inbound, 1, nil),
                try ends(dwell, 0, inbound),
                try ends(outward, 0, inbound)
            ]
        }
        let free = try same()
        for e in free { #expect(LiveGeo.distM(e.0, free[0].0) < 0.5 && LiveGeo.distM(e.1, free[0].1) < 0.5) }
        #expect(abs(LiveGeo.distM(free[0].0, b) - 21) < 1)
        // with a mark the front halts at it
        bodies.stopMark = { p, _ in LiveGeo.distM(p, b) < 1 ? b : nil }
        for e in try same() { #expect(LiveGeo.distM(e.1, b) < 1) }
        // one that is too far off the edge does not count
        bodies.stopMark = { _, _ in LiveGeo.offset(zero, east: 0, north: 12) }
        for (e, f) in zip(try same(), free) { #expect(LiveGeo.distM(e.1, f.1) < 0.1) }
    }

    @Test func oneWithoutAWayHasNoBody() {
        #expect(VehicleBodies().body(
            VehicleHop(from: at(0), to: at(0), dep: 0, arr: 0, nextSeq: 1, mode: .tram),
            share: 0,
            length: 40,
            before: nil
        ) == nil)
    }

    @Test func oneBehindTheOtherAtAStopAndNeverBack() throws {
        let s = at(0), n = at(400), p = at(-400), layout = VehicleLayout()
        layout.bodies.stopMark = { q, _ in LiveGeo.distM(q, s) < 1 ? s : nil }
        let first = tram(
            "a",
            VehicleHop(
                from: s,
                to: s,
                dep: 200,
                arr: 0,
                nextSeq: 5,
                point: s,
                onward: OnwardHop(nextSeq: 6, to: n, dep: 200, arr: 260, way: way(s, n)),
                mode: .tram
            )
        )
        func second(_ t: Double) -> MapVehicle {
            tram(
                "b",
                VehicleHop(
                    from: p,
                    to: s,
                    dep: 0,
                    arr: 60,
                    nextSeq: 5,
                    frac: t / 60,
                    t: t,
                    way: way(p, s),
                    onward: OnwardHop(nextSeq: 6, to: n, dep: 300, arr: 360, way: way(s, n)),
                    mode: .tram
                )
            )
        }
        var last = -Double.infinity, gap = Double.infinity
        for k in 0 ..< 700 {
            let t = Double(k) / 10, list = [first, second(min(60, t))]
            layout.step(list, at: t, clock: t)
            let placed = layout.place(list, clock: t) { _, _ in .yes }
            let front = east(try #require(placed.first { $0.vehicle.id == "b" }?.cars?.last?.1))
            #expect(front >= last - 0.01)
            last = front
            if t >
                50 { gap = min(gap, east(try #require(placed.first { $0.vehicle.id == "a" }?.cars?.first?.0)) - front) }
        }
        #expect(gap > 0)
    }

    /// At its first stop a bus is drawn with its rear at the stop, the next one behind it: neither goes back, and the camera that goes with one looks at its middle and never leaps.
    @Test func theCameraIsAtTheMiddleOfABusAtItsFirstStop() throws {
        let s = at(0), n = at(400), layout = VehicleLayout()
        func bus(_ id: String, _ dep: Double) -> MapVehicle {
            MapVehicle(
                id: id,
                hop: VehicleHop(from: s, to: n, dep: dep, arr: dep + 40, nextSeq: 2, way: way(s, n), mode: .bus),
                make: .of(mode: .bus, category: "B", operator: "", name: id),
                line: ShownLine(category: "B", number: id),
                headsign: ""
            )
        }
        // (the second says only 15 s later that it has left)
        func list(_ t: Double) -> [MapVehicle] {
            [bus("1", 20), bus("2", t < 36 ? 1000 : 21)]
        }
        var last: [String: Double] = [:], most = 0.0
        for k in 0 ..< 700 {
            let t = Double(k) / 10
            layout.step(list(t), at: t, clock: t)
            for p in layout.place(list(t), clock: t, seen: { _, _ in .yes }) {
                let cars = try #require(p.cars), m = east(try #require(layout.middle(of: p.vehicle))),
                    drawn = (east(cars[0].0) + east(cars[cars.count - 1].1)) / 2
                #expect(abs(m - drawn) < 0.2, "\(p.vehicle.id) \(t): \(m) \(drawn)")
                #expect(
                    last[p.vehicle.id].map { m > $0 - 0.01 && m - $0 < 4 } ?? true,
                    "\(p.vehicle.id) \(t): \(m) after \(last[p.vehicle.id] ?? 0)"
                )
                last[p.vehicle.id] = m
                most = max(most, east(layout.shown[p.vehicle.id]!.coordinate) - m)
            }
        }
        #expect(most > 1, "one was kept back")
    }

    /// The one the camera goes along with is where the camera had it, however much later the others are drawn.
    @Test func theOneTheCameraIsWithMovesWithTheCameraOnly() throws {
        let s = at(0), n = at(400), layout = VehicleLayout()
        let list = ["a", "b"].map { tram(
            $0,
            VehicleHop(from: s, to: n, dep: 0, arr: 40, nextSeq: 5, way: way(s, n), mode: .tram)
        ) }
        layout.step(list, at: 10, clock: 10)
        let placed = layout.place(list, clock: 10) { _, _ in .yes },
            a = try #require(placed.first { $0.vehicle.id == "a" })
        let was = try #require(layout.shown["a"]).f, other = try #require(layout.shown["b"]).f
        layout.step(list, at: 10.5, clock: 10.5, led: "a")
        #expect(layout.shown["a"]?.f == was && layout.shown["b"]!.f > other)
        layout.step(one: list[0], at: 10.5, clock: 10.5)
        let gone = east(try #require(layout.again(a).cars?.last?.1)) - east(try #require(a.cars?.last?.1))
        let went = (try #require(layout.shown["a"]).f - was) * 400
        #expect(went > 1 && abs(gone - went) < 0.1)
    }

    /// On the resting map only those are laid anew that are seen to have moved, or look otherwise: the others keep their number.
    @Test func whoHasNotMovedLiesAsItLay() throws {
        let s = at(0), n = at(400), layout = VehicleLayout()
        let goes = tram("goes", VehicleHop(from: s, to: n, dep: 0, arr: 40, nextSeq: 5, way: way(s, n), mode: .tram))
        var stands = tram(
            "stands",
            VehicleHop(
                from: at(0, 90),
                to: at(400, 90),
                dep: -5e8,
                arr: 5e8,
                nextSeq: 5,
                way: way(at(0, 90), at(400, 90)),
                mode: .tram
            )
        )
        func place(_ t: Double, slack: Double, exact: String? = nil) -> [String: VehicleLayout.Placed] {
            let list = [goes, stands]
            layout.step(list, at: t, clock: t)
            return Dictionary(uniqueKeysWithValues: layout.place(list, clock: t, slack: slack, exact: exact) { _, _ in
                .yes
            }.map { (
                $0.vehicle.id,
                $0
            ) })
        }
        for t in stride(from: 9.0, through: 10, by: 0.1) { _ = place(t, slack: 0.5) }
        let first = place(10, slack: 0), later = place(10.02, slack: 0.5)
        #expect(later["goes"]?.stamp == first["goes"]?.stamp && later["stands"]?.stamp == first["stands"]?.stamp)
        // (what it is behind by does not add up)
        var last = try #require(first["goes"]), jumps = 0
        for k in 1 ... 40 {
            let p = try #require(place(10.02 + Double(k) * 0.02, slack: 0.5)["goes"]),
                gone = east(try #require(p.cars?.last?.1)) - east(try #require(last.cars?.last?.1))
            #expect(p.stamp == last.stamp ? gone == 0 : gone > 0.5 && gone < 1)
            jumps += p.stamp == last.stamp ? 0 : 1
            last = p
        }
        #expect(jumps > 5 && jumps < 20)
        // the one the camera goes along with lies exactly where it is
        #expect(place(10.83, slack: 0.5, exact: "goes")["goes"]?.stamp != last.stamp)
        // one that has not moved at all lies as it lay without any slack, until it looks otherwise
        #expect(place(10.9, slack: 0)["stands"]?.stamp == first["stands"]?.stamp)
        stands.live = false
        let faded = try #require(place(11, slack: 0.5)["stands"])
        #expect(faded.stamp != first["stands"]?.stamp && !faded.vehicle.live)
    }

    @Test func threeAtOneStopStandInARow() throws {
        let s = at(0), n = at(400), p = at(-400), layout = VehicleLayout()
        layout.bodies.stopMark = { q, _ in LiveGeo.distM(q, s) < 1 ? s : nil }
        let list = (1 ... 3).map { i -> MapVehicle in
            var h = VehicleHop(from: s, to: s, dep: Double(i) * 30, arr: 0, nextSeq: 5, point: s,
                               onward: OnwardHop(
                                   nextSeq: 6,
                                   to: n,
                                   dep: Double(i) * 30,
                                   arr: Double(i) * 30 + 60,
                                   way: way(s, n)
                               ), mode: .tram)
            h.behind = way(p, s)
            return tram("\(i)", h)
        }
        layout.step(list, at: 0, clock: 0)
        let x = layout.place(list, clock: 0) { _, _ in .yes }
            .compactMap { v in v.cars.map { (east($0[0].0) + east($0[$0.count - 1].1)) / 2 } }.sorted(by: >)
        try #require(x.count == 3)
        #expect(x[0] - x[1] > 39.5)
        #expect(x[1] - x[2] > 39.5)
    }

    // MARK: Out of each other's way

    private func train(_ id: String, _ hop: VehicleHop, _ category: String = "S") -> MapVehicle {
        var hop = hop
        hop.mode = .rail
        return MapVehicle(
            id: id,
            hop: hop,
            make: .of(mode: .rail, category: category, operator: "", name: id),
            line: ShownLine(category: category, number: id),
            headsign: ""
        )
    }

    /// The least distance between the middle lines of the coaches of two that are to be seen (m).
    private func apart(_ a: VehicleLayout.Placed, _ b: VehicleLayout.Placed) -> Double {
        var least = Double.infinity
        for i in a.seen { for j in b.seen {
            guard let p = a.cars?[i], let q = b.cars?[j] else { continue }
            for k in 0 ... 4 {
                let t = Double(k) / 4, c = CLLocationCoordinate2D(
                    latitude: p.0.latitude + (p.1.latitude - p.0.latitude) * t,
                    longitude: p.0.longitude + (p.1.longitude - p.0.longitude) * t
                )
                least = min(least, LiveGeo.project(c, onSegment: q.0, q.1).d)
            }
        } }
        return least
    }

    /// Plays two for `seconds` and gives the least distance between them, and how far each front got.
    private func play(_ list: [MapVehicle], seconds: Double,
                      from: Double = 0) throws -> (least: Double, last: [VehicleLayout.Placed], back: Double)
    {
        let layout = VehicleLayout()
        var least = Double.infinity, last: [VehicleLayout.Placed] = []
        for k in 0 ... Int(seconds * 10) {
            let t = from + Double(k) / 10
            layout.step(list, at: t, clock: t)
            last = layout.place(list, clock: t) { _, _ in .yes }
            if last.count == 2 { least = min(least, apart(last[0], last[1])) }
        }
        // (how far from where its times have it one is drawn)
        let back = last.map { LiveGeo.distM($0.middle, layout.shown[$0.vehicle.id]!.coordinate) }.max() ?? 0
        return (least, last, back)
    }

    /// Round a bend the one behind waits for the one that stands at the stop, though the straight lines through them differ.
    @Test func behindOneAnotherRoundABend() throws {
        let bend = (0 ... 20).map { k in let a = Double(k) / 20 * .pi / 2; return at(300 * sin(a), 300 * (1 - cos(a))) }
        let path = HopWayData(path: Polyline.encode(bend, precision: Polyline.hopPrecision)), end = bend[20]
        var stands = VehicleHop(from: end, to: end, dep: 500, arr: 0, nextSeq: 5, point: end)
        stands.behind = path
        let comes = VehicleHop(from: bend[0], to: end, dep: 0, arr: 40, nextSeq: 5, way: path)
        #expect(try play([train("a", stands), train("b", comes)], seconds: 80).least > 1.5)
    }

    @Test func atACrossingOneWaits() throws {
        let a = VehicleHop(from: at(-600), to: at(600), dep: 0, arr: 80, nextSeq: 2, way: way(at(-600), at(600)))
        let b = VehicleHop(
            from: at(0, -600),
            to: at(0, 600),
            dep: 0,
            arr: 82,
            nextSeq: 2,
            way: way(at(0, -600), at(0, 600))
        )
        let run = try play([train("a", a), train("b", b)], seconds: 140)
        #expect(run.least > 1.4)
        // and both arrive
        for p in run.last { #expect(p.shown.f == 1 && p.speed < 0.5, "\(p.vehicle.id) \(p.speed)") }
    }

    /// Two at one platform, one after the other: the one that leaves first is in front and is not held back, though the other one's point is as far along.
    @Test func whoLeavesFirstIsInFront() throws {
        let line = way(at(-2000), at(0)), on = way(at(0), at(2000))
        func at0(_ dep: Double) -> VehicleHop {
            var h = VehicleHop(from: zero, to: zero, dep: dep, arr: 0, nextSeq: 5, point: zero)
            (h.behind, h.onward) = (line, OnwardHop(nextSeq: 6, to: at(2000), dep: dep, arr: dep + 100, way: on))
            return h
        }
        for list in [[train("a", at0(300)), train("b", at0(20))], [train("b", at0(20)), train("a", at0(300))]] {
            let run = try play(list, seconds: 60), b = try #require(run.last.first { $0.vehicle.id == "b" }),
                a = try #require(run.last.first { $0.vehicle.id == "a" })
            #expect(east(b.middle) > 500 && b.seen.count == b.cars?.count, "\(east(b.middle))")
            #expect(east(a.middle) < 60 && a.seen.count == a.cars?.count)
        }
    }

    /// One stands on the line for minutes, as an answer has it whose train is long gone: the next one does not wait behind it for ever, and is not seen to leap.
    @Test func noneWaitsFarBehindItsTimes() throws {
        var stands = VehicleHop(from: zero, to: zero, dep: 5000, arr: 0, nextSeq: 5, point: zero)
        stands.behind = way(at(-3000), zero)
        let list = [
            train("a", stands),
            train(
                "b",
                VehicleHop(from: at(-3000), to: at(3000), dep: 0, arr: 240, nextSeq: 2, way: way(at(-3000), at(3000)))
            )
        ]
        let layout = VehicleLayout()
        var least = 1.0, most = 0.0, was: Double?
        for k in 0 ... 2300 {
            let t = Double(k) / 10
            layout.step(list, at: t, clock: t)
            let b = try #require(layout.place(list, clock: t) { _, _ in .yes }.first { $0.vehicle.id == "b" }),
                e = east(b.middle)
            if let was, abs(e - was) > 20 { #expect(b.shown.strength < 0.4) }
            (least, most, was) = (min(least, b.shown.strength), max(most, east(layout.shown["b"]!.coordinate) - e), e)
        }
        #expect(least < 0.4 && most > 100 && most < 520, "\(least) \(most)")
        #expect(abs((was ?? 0) - 2750) < 150, "\(was ?? 0)")
    }

    /// One in a tunnel under the other one, as the survey has their heights: none waits.
    @Test func thoseAtOtherHeightsDoNotMeet() throws {
        func one(
            _ id: String,
            _ sea: Float,
            _ w: HopWayData,
            _ from: CLLocationCoordinate2D,
            _ to: CLLocationCoordinate2D
        ) -> MapVehicle {
            var w = w
            w.path = w.path?.surveyed(WaySurvey(sea: Array(repeating: sea, count: 61), limits: []))
            return train(id, VehicleHop(from: from, to: to, dep: 0, arr: 80, nextSeq: 2, way: w))
        }
        func late(_ under: Float) throws -> Double {
            let list = [
                one("a", 400, way(at(-600), at(600)), at(-600), at(600)),
                one("b", under, way(at(0, -600), at(0, 600)), at(0, -600), at(0, 600))
            ]
            return try play(list, seconds: 45).back
        }
        #expect(try late(392) < 1)
        #expect(try late(400) > 20)
    }

    @Test func thoseThatComeTowardsEachOtherKeepToTheirSide() throws {
        let a = VehicleHop(from: at(-600), to: at(600), dep: 0, arr: 80, nextSeq: 2, way: way(at(-600), at(600)))
        let b = VehicleHop(from: at(600), to: at(-600), dep: 0, arr: 80, nextSeq: 2, way: way(at(600), at(-600)))
        let layout = VehicleLayout(), list = [train("a", a), train("b", b)]
        var least = Double.infinity, before: [String: Double] = [:], side = 0.0
        for k in 0 ... 800 {
            let t = Double(k) / 10
            layout.step(list, at: t, clock: t)
            let p = layout.place(list, clock: t) { _, _ in .yes }
            least = min(least, apart(p[0], p[1]))
            for v in p { // no jump to the side
                let y = LiveGeo.xy(try #require(v.cars?.last?.1), from: zero).y
                #expect(abs(y - (before[v.vehicle.id] ?? y)) < 0.3)
                before[v.vehicle.id] = y
            }
            if abs(t - 40) < 0.05 {
                side = try #require(before["a"])
                #expect(
                    abs(LiveGeo.xy(try #require(layout.middle(of: list[0])), from: zero).y - side) < 0.2,
                    "the camera that goes along is there too"
                )
            }
        }
        #expect(least > 2.8)
        #expect(side > 1, "trains keep to the left")
        #expect(abs(before["a"] ?? 9) < 0.1, "and go back to their line")
    }

    /// On the open line both directions are drawn on one line, or it has a single track: a fast one that meets a slow one there does not brake for it, nor the other way round.
    @Test(arguments: [
        (600.0, 75.0),
        (75, 600),
        (240, 60),
        (90, 150),
        (75, 75)
    ]) func onTheOpenLineNoneWaitsForOneThatComes(times: (Double, Double)) throws {
        let list = [
            train("a", VehicleHop(
                from: at(-1500),
                to: at(1500),
                dep: 0,
                arr: times.0,
                nextSeq: 2,
                way: way(at(-1500), at(1500))
            )),
            train(
                "b",
                VehicleHop(
                    from: at(1500),
                    to: at(-1500),
                    dep: 0,
                    arr: times.1,
                    nextSeq: 2,
                    way: way(at(1500), at(-1500))
                )
            )
        ], layout = VehicleLayout()
        var most = 0.0
        for k in 0 ... Int(min(times.0, times.1) * 10) {
            let t = Double(k) / 10
            layout.step(list, at: t, clock: t)
            for p in layout.place(list, clock: t, seen: { _, _ in .yes }) { most = max(
                most,
                abs(east(p.middle) - east(layout.shown[p.vehicle.id]!.coordinate))
            ) }
        }
        #expect(most < 5, "\(most) m behind its times")
    }

    /// One that makes good what it is behind, as its departure is known only now, speeds up faster than others: with nothing in front of it it is drawn where it is, and not hundreds of metres behind.
    @Test func withNothingInFrontNoneIsHeldBack() throws {
        func answer(_ dep: Double) -> [MapVehicle] {
            [train(
                "a",
                VehicleHop(from: at(0), to: at(9000), dep: dep, arr: dep + 300, nextSeq: 2, way: way(at(0), at(9000)))
            )]
        }
        let layout = VehicleLayout()
        var most = 0.0, fastest = 0.0
        for k in 0 ... 2000 {
            let t = Double(k) / 10, list = answer(t < 40 ? 60 : 0)
            layout.step(list, at: t, clock: t)
            for p in layout.place(list, clock: t, seen: { _, _ in .yes }) { (most, fastest) = (
                max(most, abs(east(p.middle) - east(layout.shown[p.vehicle.id]!.coordinate))),
                max(fastest, p.shown.speed)
            ) }
        }
        #expect(fastest > 35 && most < 5, "\(most) m behind, \(fastest) m/s")
    }

    /// What is far away is left out by the corners round it: with many points on a way the same comes out as when all of it is measured.
    @Test func aWayOfManyPointsMeetsWhereOneOfFewDoes() throws {
        func way(_ from: SIMD2<Double>, _ to: SIMD2<Double>, _ n: Int) throws -> VehicleTrack {
            try #require(VehicleTrack(
                (0 ... n).map { from + (to - from) * (Double($0) / Double(n)) },
                body: 200,
                width: 2.9
            ))
        }
        for (from, to) in [
            (SIMD2(150.0, -60.0), SIMD2(420.0, 90.0)),
            (SIMD2(-80, 1), SIMD2(500, 1)),
            (SIMD2(600, 0), SIMD2(0, 0.5)),
            (SIMD2(0, 4.2), SIMD2(600, 4.2))
        ] {
            let few = try way(SIMD2(0, 0), SIMD2(600, 0), 1).meeting(way(from, to, 1)), many = try way(
                SIMD2(0, 0),
                SIMD2(600, 0),
                97
            ).meeting(way(from, to, 83))
            #expect((few == nil) == (many == nil) && few?.ahead == many?.ahead)
            for (x, y) in [(few?.a, many?.a), (few?.b, many?.b)] {
                #expect((x == nil) == (y == nil))
                guard let x, let y else { continue }
                #expect(abs(x.from - y.from) < 0.01 && abs(x.to - y.to) < 0.01 && abs(x.there - y.there) < 0.01 && x
                    .deep == y.deep && abs(x.turn - y.turn) < 0.001)
            }
        }
    }

    @Test func onlyThoseOfOneKindThatComeCloseAreCompared() throws {
        func way(_ y: Double) throws -> VehicleTrack {
            try #require(VehicleTrack(
                [SIMD2(0, y), SIMD2(100, y)],
                body: 50,
                width: 3
            ))
        }
        let tracks = try [(1, way(0)), (2, way(1)), (1, way(2.9)), (1, way(6)), (2, way(40))].map { (
            kind: $0.0,
            track: $0.1
        ) }
        #expect(VehicleTrack.close(tracks).map { [$0.0, $0.1] } == [[0, 2]])
    }

    /// A train that stands is not laid anew on the resting map, but in each frame in which it goes over to another platform's track: else it would stay as pale as it was in the first of them.
    @Test func oneThatGoesOverToAnotherTrackIsLaidInEachFrame() throws {
        let layout = VehicleLayout(), make = VehicleMake.of(mode: .rail, category: "IC", operator: "SBB", name: "IC 1")
        func placed(_ north: Double, _ t: Double) throws -> VehicleLayout.Placed {
            let stop = at(0, north)
            var hop = VehicleHop(from: stop, to: stop, dep: 0, arr: 0, nextSeq: 2, point: stop, mode: .rail)
            hop.behind = way(at(-2000, north), stop)
            let v = MapVehicle(
                id: "train",
                hop: hop,
                make: make,
                line: ShownLine(category: "IC", number: "1"),
                headsign: ""
            )
            layout.step([v], at: t, clock: t)
            return try #require(layout.place([v], clock: t, slack: 0.5) { _, _ in .yes }.first)
        }
        let stands = try placed(0, 10)
        #expect(try placed(0, 10.05).stamp == stands.stamp)
        var stamps = [stands.stamp], strengths: [Double] = [], t = 10.1, p = try placed(12, t)
        while p.shown.change != nil, t < 12 {
            stamps.append(p.stamp)
            strengths.append(p.shown.strength)
            t += 0.05
            p = try placed(12, t)
        }
        #expect(strengths.count > 8 && Set(stamps).count == strengths.count + 1, "\(stamps)")
        #expect(
            (strengths.min() ?? 1) < 0.1 && zip(strengths, strengths.dropFirst()).allSatisfy { $0 != $1 },
            "\(strengths)"
        )
        #expect(p.shown.strength == 1 && !stamps.contains(p.stamp))
        #expect(LiveGeo.distM(p.shown.coordinate, at(0, 12)) < 1, "there, as near as a way's five decimals say")
        #expect(
            try placed(12, t + 0.05).stamp == p.stamp && placed(12, t + 0.1).stamp == p.stamp,
            "then it rests again"
        )
    }

    /// What is drawn of a bus, its middle for the camera and the way others look at go over to the deck by one value; a tram stays on its rails, and on the flat map all do.
    @Test func aBusIsDrawnOnItsDeckAndATramOnItsRails() throws {
        let n = 401, aside = (0 ..< n).map { WayHeights.small((180 ... 220).contains($0) ? -3 : 0) }
        let heights = WayHeights(
            [Float](repeating: 0, count: n),
            under: [Bool](repeating: false, count: n),
            aside: aside,
            version: 1
        )
        let decks = { (ride: RideWay, _: Double) in Optional(RideHeights(ride, now: heights)) }
        func one(_ id: String, _ mode: Kante_V1_Mode, _ from: CLLocationCoordinate2D,
                 _ to: CLLocationCoordinate2D) -> MapVehicle
        {
            MapVehicle(
                id: id,
                hop: VehicleHop(from: from, to: to, dep: 0, arr: 200, nextSeq: 2, frac: 0.5, t: 100, way: way(from, to),
                                mode: mode),
                make: .of(mode: mode, category: "", operator: "", name: "1"),
                line: ShownLine(category: "", number: "1"),
                headsign: ""
            )
        }
        func north(_ c: CLLocationCoordinate2D) -> Double {
            LiveGeo.xy(c, from: zero).y
        }
        for mode in [Kante_V1_Mode.bus, .tram] {
            let layout = VehicleLayout(), v = one("a", mode, at(0), at(2000))
            layout.step([v], at: 100, clock: 100)
            let p = try #require(layout.place([v], clock: 100, decks: decks) { _, _ in .yes }.first),
                up = mode == .bus ? 3.0 : 0, ends = try #require(p.cars)
            #expect(ends.allSatisfy { abs(north($0.0) - up) < 0.05 && abs(north($0.1) - up) < 0.05 }, "\(mode)")
            let middle = try #require(layout.middle(of: v)), again = layout.again(p).middle
            #expect(LiveGeo.distM(p.middle, middle) < 0.05 && LiveGeo.distM(p.middle, again) < 0.05)
            // laid flat, it goes back in half a second, and up again
            func after(_ t: Double,
                       _ d: ((RideWay, Double) -> RideHeights?)?) throws -> Double
            {
                north(try #require(layout.place(
                    [v],
                    clock: t,
                    decks: d
                ) { _, _ in .yes }.first).middle)
            }
            let found = [try after(100.1, nil), try after(101, nil), try after(101.1, decks), try after(102, decks)]
            // (from rest the first step is that of 0.05 s)
            #expect(zip(found, [up * 0.9, 0, up * 0.1, up]).allSatisfy { abs($0 - $1) < 0.05 }, "\(mode) \(found)")
        }
        // one that comes towards it 3.5 m to its left is out of its way, but not once that one is on its deck: both give way
        func gives(_ d: ((RideWay, Double) -> RideHeights?)?) throws -> Double {
            let layout = VehicleLayout(), a = one("a", .bus, at(0), at(2000)), b = one(
                "b",
                .bus,
                at(2000, 3.5),
                at(0, 3.5)
            )
            let onlyA = d.map { d in { (ride: RideWay, m: Double) in ride.now == a.hop.way?.path ? d(ride, m) : nil } }
            var t = 100.0, last = 0.0
            while t < 101 { layout.step([a, b], at: 100, clock: t); last = north(try #require(layout.place(
                [a, b],
                clock: t,
                decks: onlyA
            ) { _, _ in .yes }.last).middle); t += 0.05 }
            return last - 3.5
        }
        let flat = try gives(nil), onDeck = try gives(decks)
        // (a way's five decimals are half a metre)
        #expect(abs(flat) < 0.5 && onDeck > flat + 0.5, "\(flat) \(onDeck)")
    }

    /// A stop on a bridge, on whose deck buses drive 3 m beside the timetable's way: 100 m of the 400 m to it and from it.
    private struct OnABridge {
        let layout = VehicleLayout(), comes: MapVehicle, stands: MapVehicle, leaves: MapVehicle, ways: [EncodedPath]
        /// Metres to the north as the camera has it, as it is drawn then, and as it is laid with the camera.
        func north(_ v: MapVehicle, _ p: VehicleLayout.Placed, _ zero: CLLocationCoordinate2D) throws -> [Double] {
            [try #require(layout.middle(of: v)), p.middle, layout.again(p).middle].map { LiveGeo.xy($0, from: zero).y }
        }
        /// It drives into the stop, up to the last frame in which it is on its way there: when that is.
        func comesToTheStop(_ decks: @escaping VehicleLayout.Decks) -> Double {
            layout.step(one: comes, at: 59, clock: 10)
            _ = layout.place([comes], clock: 10, decks: decks) { _, _ in .yes }
            var t = 10.0
            while layout.shown["bus"]!.f < 1, t < 20 {
                t += 0.1
                layout.step(one: stands, at: 65, clock: t)
                _ = layout.place([stands], clock: t, decks: decks) { _, _ in .yes }
            }
            return t
        }
        /// The heights of those of its ways that are known.
        func decks(_ known: [Int]) -> VehicleLayout.Decks {
            func heights(_ p: EncodedPath?) -> WayHeights? {
                guard let p, let i = ways.firstIndex(of: p), known.contains(i) else { return nil }
                return WayHeights(
                    [Float](repeating: 0, count: 81),
                    under: [],
                    aside: (0 ..< 81).map { WayHeights.small((i == 0 ? $0 >= 60 : $0 <= 20) ? -3 : 0) },
                    version: i + 1
                )
            }
            return { ride, _ in heights(ride.now).map { RideHeights(
                ride,
                now: $0,
                behind: heights(ride.behind),
                next: heights(ride.next)
            ) } }
        }
    }
    private func bridge() -> OnABridge {
        func bus(_ hop: VehicleHop) -> MapVehicle {
            MapVehicle(
                id: "bus",
                hop: hop,
                make: .of(mode: .bus, category: "B", operator: "", name: "1"),
                line: ShownLine(category: "B", number: "1"),
                headsign: ""
            )
        }
        let a = at(-400), b = at(0), c = at(400), to = way(a, b), from = way(b, c), on = OnwardHop(
            nextSeq: 3,
            to: c,
            dep: 75,
            arr: 135,
            way: from
        )
        var stands = VehicleHop(from: b, to: b, dep: 75, arr: 60, nextSeq: 2, onward: on, mode: .bus),
            leaves = VehicleHop(
                from: b,
                to: c,
                dep: 75,
                arr: 135,
                nextSeq: 3,
                way: from,
                mode: .bus
            )
        (stands.behind, leaves.behind) = (to, to)
        return OnABridge(
            comes: bus(VehicleHop(from: a, to: b, dep: 0, arr: 60, nextSeq: 2, way: to, onward: on, mode: .bus)),
            stands: bus(stands),
            leaves: bus(leaves),
            ways: [to.path!, from.path!]
        )
    }

    /// The metres of its ways are counted from the stop as soon as it is there: the deck it had is read as many metres further on, until the new one's is asked for. And back, for one that is put onto the way before it (as on its second round).
    @Test(arguments: [true, false]) func aBusStaysOnItsDeckFromOneHopToTheNext(goesOn: Bool) throws {
        let b = bridge(), decks = b.decks([0, 1])
        var then = goesOn ? b.stands : b.comes, t = 10.0
        if goesOn { t = b.comesToTheStop(decks) } else { then.hop.nextSeq = 5; b.layout.step(
            one: b.leaves,
            at: 76,
            clock: t
        ) }
        let was = try #require(b.layout.shown["bus"]),
            p = try #require(b.layout.place([then], clock: t, decks: decks) { _, _ in .yes }.first),
            before = try b.north(
                then,
                p,
                zero
            )
        #expect(
            !was.stands && was.seq == (goesOn ? 2 : 3) && before.allSatisfy { abs($0 - 3) < 0.05 },
            "\(before)"
        )
        // (the camera asks first, then the frame lays it: with the heights it had, and with those of its new ways)
        b.layout.step(one: then, at: goesOn ? 65 : 59, clock: t + 0.02)
        #expect(b.layout.shown["bus"]?.stands == goesOn && b.layout.shown["bus"]?.seq == then.hop.nextSeq)
        let on = try b.north(then, p, zero), known = b.layout.again(p, decks: decks).middle
        #expect(
            abs(on[0] - 3) < 0.05 && abs(on[2] - 3) < 0.05 && abs(LiveGeo.xy(known, from: zero).y - 3) < 0.05,
            "\(on)"
        )
        let q = try #require(b.layout.place([then], clock: t + 0.02, decks: decks) { _, _ in .yes }.first),
            there = try b.north(
                then,
                q,
                zero
            )
        #expect(there.allSatisfy { abs($0 - 3) < 0.05 }, "\(there)")
    }

    /// Where the heights of the ways it goes on to are not known yet, or the map is being laid flat, it goes back to its way within half a second, and not at once.
    @Test func aBusLeavesADeckThatIsNotKnownSoftly() throws {
        for isFlat in [false, true] {
            let b = bridge(), first = b.decks([0]), then = isFlat ? nil : first
            // (from the next frame on it stands there: its ways are the next one, and behind it the one it came)
            var found: [Double] = [], t = b.comesToTheStop(first)
            for _ in 0 ..< 8 {
                t += 0.1
                b.layout.step(one: b.stands, at: 65, clock: t)
                let p = try #require(b.layout.place([b.stands], clock: t, decks: then) { _, _ in .yes }.first),
                    north = try b.north(
                        b.stands,
                        p,
                        zero
                    )
                #expect(north.allSatisfy { abs($0 - north[0]) < 0.05 }, "\(north)")
                found.append(north[0])
            }
            #expect(
                found[0] > 2.3 && zip([3] + found, found)
                    .allSatisfy { $0 - $1 < 0.65 && $0 >= $1 - 0.01 } && abs(found[7]) < 0.05,
                "\(isFlat) \(found)"
            )
            // and it comes back as softly when they are there
            b.layout.step(one: b.stands, at: 65, clock: t + 0.1)
            let p = try #require(b.layout.place([b.stands], clock: t + 0.1, decks: b.decks([0, 1])) { _, _ in
                .yes
            }.first)
            #expect(abs(LiveGeo.xy(p.middle, from: zero).y - 0.3) < 0.05)
        }
    }

    /// Tilted back before it was all flat it goes on from where it is. One that stands is laid anew in each of these frames, and asks for them; before and after it rests, with the same stamp.
    @Test func aStandingBusGoesOverFrameByFrame() throws {
        let b = bridge(), decks = b.decks([0, 1])
        func lay(_ t: Double, _ isTilted: Bool) throws -> (north: Double, stamp: Int, isEasing: Bool) {
            b.layout.step([b.stands], at: 65, clock: t)
            let p = try #require(
                b.layout.place([b.stands], clock: t, slack: 0.5, decks: isTilted ? decks : nil) { _, _ in
                    .yes
                }.first
            )
            return (LiveGeo.xy(p.middle, from: zero).y, p.stamp, b.layout.isEasing)
        }
        let rests = [try lay(10, true), try lay(10.1, true), try lay(10.2, true)]
        #expect(rests.allSatisfy { abs($0.north - 3) < 0.05 && $0.stamp == rests[0].stamp && !$0.isEasing }, "\(rests)")
        let goes = try [(10.3, false), (10.4, false), (10.5, false), (10.6, true), (10.7, true)].map { try lay(
            $0.0,
            $0.1
        ) }
        #expect(
            zip(goes, [2.7, 2.1, 1.5, 2.1, 2.7])
                .allSatisfy { abs($0.north - $1) < 0.05 && $0.isEasing } && Set(goes.map(\.stamp)).count == 5,
            "\(goes)"
        )
        let there = [try lay(10.8, true), try lay(10.9, true), try lay(11, true)]
        #expect(there.allSatisfy { abs($0.north - 3) < 0.05 && $0.stamp == there[0].stamp && !$0.isEasing }, "\(there)")
        for t in [11.1, 11.3, 11.5, 11.7, 11.9] { _ = try lay(t, false) }
        let flat = [try lay(12, false), try lay(12.1, false), try lay(12.2, false)]
        #expect(flat.allSatisfy { abs($0.north) < 0.05 && !$0.isEasing } && flat[1].stamp == flat[2].stamp, "\(flat)")
        // (a map at rest is drawn four times a second: half of the way would be one step)
        let up = [try lay(12.45, true), try lay(12.47, true)]
        #expect(abs(up[0].north - 0.3) < 0.05 && up[0].isEasing && abs(up[1].north - 0.42) < 0.05, "\(up)")
        for t in [12.6, 12.8, 13, 13.2] { _ = try lay(t, true) }
        let down = [try lay(13.45, true), try lay(13.7, false), try lay(13.72, false)]
        #expect(
            abs(down[0].north - 3) < 0.05 && !down[0]
                .isEasing && abs(down[1].north - 2.7) < 0.05 && abs(down[2].north - 2.58) < 0.05,
            "\(down)"
        )
    }

    /// Those that are only near the picture ask for no heights: a hundred ways would be made for nobody.
    @Test func whoIsOutOfThePictureAsksForNoHeights() throws {
        let b = bridge(), decks = b.decks([0, 1])
        var asked = 0
        let count: VehicleLayout.Decks = { asked += 1; return decks($0, $1) }
        b.layout.step([b.stands], at: 65, clock: 10)
        for (t, seen) in [(10.0, VehicleLayout.Seen.yes), (10.1, .near), (10.2, .near)] { _ = b.layout.place(
            [b.stands],
            clock: t,
            decks: count
        ) { _, _ in seen } }
        #expect(asked == 1)
        #expect(abs(LiveGeo.xy(
            try #require(b.layout.place([b.stands], clock: 10.3, decks: count) { _, _ in .yes }.first).middle,
            from: zero
        ).y - 3) < 0.05)
    }

    /// The way back begins where the way there ends: it does not lie on itself.
    @Test func aTrainThatTurnsRoundIsAsLongAsBefore() throws {
        let stop = at(0), back = VehicleHop(from: stop, to: stop, dep: 100, arr: 0, nextSeq: 2, point: stop,
                                            onward: OnwardHop(
                                                nextSeq: 3,
                                                to: at(-2000),
                                                dep: 100,
                                                arr: 200,
                                                way: way(stop, at(-2000))
                                            ), mode: .rail)
        var hop = back
        hop.behind = way(at(-2000), stop)
        func ends(_ v: VehicleHop, _ before: VehicleHop?) throws -> (Double, Double) {
            let l = try #require(VehicleBodies().body(v, share: 0, length: 300, before: before))
            return (east(l[0]), east(l[l.count - 1]))
        }
        let stands = try ends(hop, nil)
        #expect(abs(stands.0 + 150) < 2 && abs(stands.1 - 150) < 2, "\(stands)")
        var leaves = VehicleHop(
            from: stop,
            to: at(-2000),
            dep: 100,
            arr: 200,
            nextSeq: 3,
            way: way(stop, at(-2000)),
            mode: .rail
        )
        leaves.behind = hop.behind
        let gone = try ends(leaves, nil)
        #expect(abs(gone.0 - 150) < 2 && abs(gone.1 + 150) < 2, "\(gone)")
    }

    /// Who is on the map is what the answers say, and one they leave out stays for two more.
    @Test func oneAnAnswerLeavesOutStaysForTwoMore() throws {
        let hop = VehicleHop(from: at(0), to: at(100), dep: 0, arr: 60, nextSeq: 1), layout = VehicleLayout()
        var list = ["a", "b"].map { tram($0, hop) }
        func answer(_ ids: [String], _ t: Double) -> VehicleLayout.Kept? {
            let rows = ids.map { VehicleLayout.Known(id: $0, at: at(0), isKept: false) }
            return layout.answer(scope: "map", time: t, clock: t, at: at(0), rows: rows)
        }
        #expect(answer(["a", "b"], 10)?.show == [0, 1])
        layout.step(list, at: 10, clock: 10)
        #expect(answer(["a"], 5) == nil, "an earlier one that took longer")
        #expect(answer(["a"], 20)?.keep == ["b"])
        #expect(answer(["a"], 30)?.keep == ["b"])
        layout.step(list, at: 30, clock: 30)
        #expect(layout.shown.count == 2)
        #expect(answer(["a"], 40)?.keep == [])
        list.removeLast()
        // nothing is heard any more: it grows pale, and goes
        layout.step(list, at: 80, clock: 80)
        #expect(layout.mark("a")?.stale == false)
        layout.step(list, at: 90, clock: 90)
        #expect(layout.mark("a")?.stale == true)
        layout.step(list, at: 161, clock: 161)
        #expect(layout.shown.isEmpty && layout.lost == ["a"])
        layout.step(list.map { $0 }, at: 162, clock: 162)
        #expect(layout.shown.isEmpty, "the list it was in does not bring it back")
        #expect(answer(["a"], 170)?.show == [0])
        layout.step(list.map { $0 }, at: 170, clock: 170)
        #expect(layout.shown.count == 1 && layout.lost.isEmpty)
        // one that is known of from elsewhere stays without any answer
        layout.held = ["a"]
        layout.step(list.map { $0 }, at: 171, clock: 171)
        layout.step(list, at: 400, clock: 400)
        #expect(layout.shown.count == 1 && layout.lost.isEmpty)
    }

    @Test func aMakeIsFoundOnce() {
        let makes = VehicleMakes(roster: { nil }), a = makes.of(
            mode: .tram,
            category: "T",
            operator: "BERNMOBIL",
            name: "9"
        )
        #expect(a == .of(mode: .tram, category: "T", operator: "BERNMOBIL", name: "9") && a == makes.of(
            mode: .tram,
            category: "T",
            operator: "BERNMOBIL",
            name: "9"
        ))
        #expect(makes.of(mode: .tram, category: "T", operator: "BERNMOBIL", name: "6") != a)
    }

    /// The shared fleet says how the parts of one stand on the heights the world knows. (Sizes, slopes, cabs and joints: engine/rust/crates/coach.)
    @Test func itsPartsStandWhereTheWorldHasThem() throws {
        let to = at(1000), layout = VehicleLayout(), one = tram("a", VehicleHop(
            from: zero, to: to, dep: 0, arr: 100, nextSeq: 2, way: way(zero, to), mode: .tram, lineName: "9"
        ))
        layout.step([one], at: 50, clock: 0)
        let placed = try #require(layout.place([one], clock: 0) { _, _ in .yes }.first), n = one.make.parts.count
        func stand(_ zero: CLLocationCoordinate2D?) throws -> VehicleLayout.Stood {
            let row = VehicleLayout.Standing(
                id: "a", cars: placed.cars.map { $0.map { [VehicleBodies.point($0.0), VehicleBodies.point($0.1)] } },
                seas: [[500, nil]] + Array(repeating: [500, 500], count: n - 1), up: nil
            ), all = layout.coaches([row], round: zero, zoom: 19, scale: 10)
            return try #require(all.first ?? nil)
        }
        let stood = try stand(zero), first = try #require(stood.coaches.first)
        #expect(stood.coaches.count == n && stood.coaches.map(\.part) == Array(0 ..< n) && stood.bar == nil)
        #expect(stood.coaches.allSatisfy { $0.rear.z == 500 && $0.front.z == 500 && $0.car == -1 })
        #expect(first.width == Float(one.make.width) && first.joint != nil && stood.coaches.last?.joint == nil)
        let middle = (first.rear.x + stood.coaches[n - 1].front.x) / 2
        #expect(abs(Double(middle) - 500) < 1)
        #expect(stood.seas[0][0] == 500 && stood.seas[0][1] == nil)
        let flat = try stand(nil)
        #expect(flat.coaches.isEmpty && flat.seas.count == n)
    }

    @Test func looks() {
        #expect(!VehicleLook.due(since: 0.1, pointsPerSecond: 3, tilted: false, free: false))
        #expect(VehicleLook.due(since: 0.1, pointsPerSecond: 3, tilted: false, free: true))
        #expect(VehicleLook.due(since: 0.016, pointsPerSecond: 40, tilted: false, free: false))
        // in the world whenever the fastest has gone half a point, and no more often than it is drawn
        #expect(!VehicleLook
            .due(since: 0.04, pointsPerSecond: 10, tilted: true, free: false, least: 1 / 30) && VehicleLook.due(
                since: 0.05,
                pointsPerSecond: 10,
                tilted: true,
                free: false,
                least: 1 / 30
            ))
        #expect(!VehicleLook
            .due(since: 0.02, pointsPerSecond: 90, tilted: true, free: false, least: 1 / 30) && VehicleLook.due(
                since: 0.033,
                pointsPerSecond: 90,
                tilted: true,
                free: false,
                least: 1 / 30
            ))
    }

    // MARK: Tunnels

    @Test func inATunnelOnlyAlongIt() {
        let t = RailTunnels(trains: [[at(0), at(500)]], trams: [[at(0, 300), at(500, 300)]])
        #expect(t.isUnder(at(100, 2), at(125, 2), .rail))
        #expect(t.isUnder(at(125, 2), at(100, 2), .rail), "either way")
        #expect(!t.isUnder(at(100, 8), at(125, 8), .rail), "another track beside it")
        #expect(!t.isUnder(at(200, -10), at(200, 10), .rail), "one that crosses above")
        #expect(!t.isUnder(at(600), at(625), .rail), "past its end")
        #expect(!t.isUnder(at(100), at(125), .tram), "a tram in the street above")
        #expect(t.isUnder(at(100, 300), at(125, 300), .tram) && !t.isUnder(at(100, 300), at(125, 300), .rail))
    }

    /// Under two hills with a gap of a few metres between, and once under a road, which does not count.
    @Test func aRideKnowsItsTunnels() {
        let t = RailTunnels(trains: [[at(500), at(1000)], [at(1020), at(1500)], [at(3000), at(3020)]])
        let s = t.stretches(of: [at(0), at(1700), at(4000)], .train)
        #expect(
            s.count == 1 && abs(s[0].lowerBound * 4000 - 500) < 31 && abs(s[0].upperBound * 4000 - 1500) < 31,
            "\(s)"
        )
        #expect(
            t.stretches(of: [at(0), at(1700), at(4000)], .bus).isEmpty && t.stretches(of: [at(0), at(4000)], .tram)
                .isEmpty,
            "on other rails, or none"
        )
        #expect(t.stretches(of: [at(0)], .train).isEmpty && t.stretches(of: [at(5), at(5)], .train).isEmpty)
    }

    @Test func theLongTunnelsAreThere() throws {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Santiago/Resources/Data").path
        let t = RailTunnels(text: try String(
            contentsOf: URL(fileURLWithPath: dir + "/Map/rail-tunnels.txt"),
            encoding: .utf8
        ))
        #expect(t.count > 5000)
        // the Zürich tram's to Schwamendingen; at the main station the trams run above the railway's
        func p(_ lat: Double, _ lon: Double) -> CLLocationCoordinate2D {
            .init(latitude: lat, longitude: lon)
        }
        #expect(!t.isUnder(p(47.37665, 8.5400), p(47.37660, 8.5403), .tram))
    }

    /// A track in the open over a tunnel, going its way: whose way it is shows over the whole stretch, not where the two cross.
    @Test func overATunnelIsNotInIt() throws {
        let above = [at(200, -6), at(500), at(800, 6)], open = [above], trains = [[at(0), at(1000)]]
        func under(_ t: RailTunnels, _ from: CLLocationCoordinate2D, _ to: CLLocationCoordinate2D,
                   f: Double) throws -> [Bool]
        {
            let layout = VehicleLayout()
            layout.tunnels = t
            let v = train(
                "a",
                VehicleHop(
                    from: from,
                    to: to,
                    dep: 0,
                    arr: 100,
                    nextSeq: 2,
                    frac: f,
                    t: 100 * f,
                    way: way(from, to),
                    mode: .rail
                )
            )
            layout.step([v], at: 100 * f, clock: 0)
            // (its carriages, and the mark it is from far away)
            return try #require(layout.place([v], clock: 0) { _, _ in .yes }.first).tunnel + [layout.isUnder(v)]
        }
        for f in [0.35, 0.5, 0.65] {
            #expect(
                try under(RailTunnels(trains: trains, open: open), at(200, -6), at(800, 6), f: f).allSatisfy { !$0 },
                "above, \(f)"
            )
            #expect(
                try under(RailTunnels(trains: trains, open: open), at(200), at(800), f: f).allSatisfy { $0 },
                "in it, \(f)"
            )
        }
        #expect(
            try under(RailTunnels(trains: trains), at(200, -6), at(800, 6), f: 0.5).contains(true),
            "no track in the open is known there"
        )
        let t = RailTunnels(trains: trains, open: open)
        #expect(t.stretches(of: above, .train).isEmpty)
        #expect(t.stretches(of: [at(200), at(800)], .train) == [0 ... 1])
    }

    /// The Forchbahn runs on the tram's tracks over the S-Bahn's tunnel at Stadelhofen, trains into Zürich's hall over the through line, and at Aarau over the tunnel of the fast ones.
    @Test func trainsInTheOpenOverATunnel() throws {
        func file(_ name: String) throws -> String {
            String(
                decoding: try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/\(name).txt"),
                as: UTF8.self
            )
        }
        let t = RailTunnels(text: try file("rail-tunnels"), open: try file("open-tracks")),
            all = RailTunnels(text: try file("rail-tunnels"))
        for (name, way) in [
            ("S18, Stadelhofen", "sua`Hshfs@q@fAe@dAWx@a@zBSv@mC`J"),
            ("EC, Zürich HB", "osd`Hogbs@oBvKa@xAeArC[lAa@zB"),
            ("S25, Zürich HB", "osd`Hogbs@oBvKYfAq@lBq@nC_@rB"),
            ("IC5, Aarau", "ate`H_d~o@zA`Fn@fBz@|B~AvDpBzD"),
            ("IR35, Aarau", "ete`Hed~o@~AfFjBdFl@zAp@zA|BlE")
        ] {
            let line = Polyline.decode(way, precision: 5)
            #expect(!all.stretches(of: line, .train).isEmpty && t.stretches(of: line, .train).isEmpty, "\(name)")
        }
        for (name, way) in [
            ("S6, Stadelhofen", "}ra`Heffs@_@R_Av@}@fA}@|Ao@~AaB`G]vAaArFgAnHUnA]pA_@hAc@bAc@z@"),
            ("IC5, Zürich HB", "m}d`Hccas@j@oCjHaa@"),
            ("IC6, Frutigen", "yvh{G_bum@k@Msp@{M_GyA}FeBcC{@")
        ] {
            let line = Polyline.decode(way, precision: 5)
            #expect(
                !t.stretches(of: line, .train).isEmpty && t.stretches(of: line, .train) == all.stretches(
                    of: line,
                    .train
                ),
                "\(name)"
            )
        }
    }

    @Test func onlyThePartsInsideAreInATunnel() throws {
        let layout = VehicleLayout()
        layout.tunnels = RailTunnels(trains: [], trams: [[at(200), at(600)]])
        let v = tram(
            "a",
            VehicleHop(
                from: at(0),
                to: at(400),
                dep: 0,
                arr: 100,
                nextSeq: 2,
                frac: 0.5,
                t: 50,
                way: way(at(0), at(400)),
                mode: .tram
            )
        )
        layout.step([v], at: 50, clock: 0)
        let p = try #require(layout.place([v], clock: 0) { _, _ in .yes }.first)
        #expect(p.tunnel.count == v.make.parts.count)
        #expect(p.tunnel.first == false && p.tunnel.last == true)
    }

    /// However seldom it is drawn, each has been looked at within a second.
    @Test func whatIsDoneNowAndThenIsDoneInTime() {
        for (n, every) in [(3, 0.25), (80, 0.25), (200, 0.25), (200, 1 / 30.0), (1000, 1 / 60.0), (200, 3)] {
            var left = n, time = 0.0
            while left > 0 { left -= VehicleLook.looks(of: n, since: every); time += every }
            #expect(time <= max(1, every) + every, "\(n) every \(every) s")
        }
    }
}
