// LOGIC_TEST
import XCTest
@testable import Santiago

/// Formations, the choice of coaches and where the answers come from (apps/web/tests/test_page_formation.mts of the web app).
final class TrainFormationTests: XCTestCase {
    private typealias F = TrainFormation
    private let bern = "8507000", olten = "8500218", zurich = "8503000", basel = "8500010", thun = "8507100", spiez = "8507483"

    private func vehicle(
        _ pos: UInt32,
        _ stops: [(String, String)],
        evn: String = "",
        type: String = "IC2000",
        _ set: (inout Kante_V1_FormationVehicle) -> Void = { _ in }
    ) -> Kante_V1_FormationVehicle {
        var v = Kante_V1_FormationVehicle()
        v.position = pos; v.evn = evn; v.typeCode = type
        v.stops = stops.map { s in .with { $0.uic = s.0; $0.sectors = s.1 } }
        set(&v)
        return v
    }
    private func stops(_ goals: [(String, [(UInt32, UInt32, String)])]) -> [Kante_V1_FormationStop] {
        goals
            .map { g in .with { $0.uic = g.0; $0.goals = g.1.map { x in
                .with { $0.fromPosition = x.0; $0.toPosition = x.1; $0.destination = x.2 }
            } } }
    }

    /// Six vehicles from Bern: 1–3 to Olten, 4–6 on to Basel; the second list repeats one and has one that joins later.
    private func answer(basel on: Bool = false) -> Kante_V1_Formation {
        func v(_ p: UInt32, _ s: String, type: String = "IC2000",
               _ set: (inout Kante_V1_FormationVehicle) -> Void) -> Kante_V1_FormationVehicle
        {
            vehicle(p, [(bern, s), (olten, "N/A")] + (on && p >= 4 ? [(basel, "N/A")] : []), evn: "x\(p)", type: type) {
                $0.number = p; set(&$0)
            }
        }
        var f = Kante_V1_Formation()
        f.stops = stops([(bern, [(1, 3, "Olten"), (4, 6, "Basel SBB")])])
        f.vehicles = [
            v(2, "A,B") { $0.seatsFirst = 60; $0.lengthM = 26.8 }, v(1, "A", type: "Re460") { $0.lengthM = 18.5 }, v(
                3,
                "B"
            ) { $0.seatsSecond = 30; $0.restaurantPlaces = 40 },
            v(4, "C") { $0.seatsSecond = 110; $0.wheelchair = true },
            v(5, "C") { $0.seatsSecond = 110; $0.closed = true },
            v(6, "D") { $0.seatsFirst = 20; $0.seatsSecond = 80; $0.status = "Deklassiert"; $0.bike = true },
            v(4, "C") { $0.seatsSecond = 110 }, vehicle(7, [(olten, "A")], evn: "x7"),
        ]
        return f
    }

    func testSectorsAndOperators() {
        for (s, want) in [
            ("A-D", "ABCD"),
            ("AB", "AB"),
            ("A,B", "AB"),
            ("c–e", "CDE"),
            ("D-A", "ABCD"),
            ("BA", "AB"),
            ("N/A", ""),
            ("", "")
        ] {
            XCTAssertEqual(F.sectorList(s).joined(), want, s)
        }
        for (op, want) in [
            ("Schweizerische Bundesbahnen SBB", "SBBP"),
            ("SBB", "SBBP"),
            ("BLS AG (bls)", "BLSP"),
            ("Schweizerische Südostbahn (sob)", "SOB"),
            ("THURBO", "THURBO"),
            ("Rhätische Bahn", "RhB"),
            ("Zentralbahn", "ZB"),
            ("Oensingen-Balsthal-Bahn", "OeBB"),
            ("Österreichische Bundesbahnen", nil),
            ("ÖBB", nil),
            ("Regionalverkehr Bern-Solothurn", nil),
            ("", nil)
        ] as [(String, String?)] {
            XCTAssertEqual(F.evu(of: op), want, op)
        }
    }

    func testCoachesAtAStop() throws {
        let cs = try XCTUnwrap(F.coaches(answer(), at: bern))
        XCTAssertEqual(cs.map(\.pos), [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(cs.map(\.kind), [.loco, .coach, .restaurant, .coach, .coach, .coach])
        XCTAssertEqual(cs.map(\.classes), [nil, .first, .second, .second, .second, .both])
        XCTAssertEqual(cs.map(\.goesTo), ["Olten", "Olten", "Olten", "Basel SBB", "Basel SBB", "Basel SBB"])
        XCTAssertEqual(cs[1].sectors, ["A", "B"])
        XCTAssertEqual(cs[0].length, 18.5)
        XCTAssertTrue(cs[4].closed && !cs[3].closed && cs[5].declassed && cs[5].bike && cs[3].wheelchair)
        XCTAssertNil(F.coaches(answer(), at: zurich))
        XCTAssertNil(F.coaches(nil, at: bern))
        XCTAssertNil(F.coaches(Kante_V1_Formation(), at: bern))
    }

    func testSeatsAreAddedHoweverManyThereAre() throws {
        func kind(_ first: UInt32, _ second: UInt32, restaurant: UInt32) throws -> TrainCoach.Kind {
            var f = Kante_V1_Formation()
            f
                .vehicles =
                [vehicle(1, [(bern, "A")]) {
                    $0.seatsFirst = first; $0.seatsSecond = second; $0.restaurantPlaces = restaurant
                }]
            return try XCTUnwrap(F.coaches(f, at: bern)?.first).kind
        }
        XCTAssertEqual(try kind(.max, 1, restaurant: 0), .coach)
        XCTAssertEqual(try kind(.max, .max, restaurant: .max), .coach, "more seats than places to eat")
        XCTAssertEqual(try kind(.max, 0, restaurant: .max), .restaurant)
        XCTAssertEqual(try kind(10, 30, restaurant: 40), .restaurant, "as many places to eat as seats")
        XCTAssertEqual(try kind(10, 31, restaurant: 40), .coach)
        XCTAssertEqual(try kind(0, 0, restaurant: 0), .other)
    }

    func testATrainThatTurnsAndOneThatIsPutTogether() throws {
        func v(_ p: UInt32, _ evn: String, _ s: String, _ from: String, _ to: String) -> Kante_V1_FormationVehicle {
            vehicle(p, [(bern, s)], evn: evn) { $0.seatsSecond = 100; $0.fromUic = from; $0.toUic = to }
        }
        var turn = Kante_V1_Formation()
        turn.vehicles = [
            v(1, "a", "A", olten, bern),
            v(2, "b", "B", olten, bern),
            v(3, "c", "C", olten, bern),
            v(1, "b", "B", bern, basel),
            v(2, "a", "A", bern, basel)
        ]
        XCTAssertEqual(F.coaches(turn, at: bern)?.map { "\($0.pos)\($0.sectors.joined())" }, ["1B", "2A"])
        XCTAssertEqual(
            F.coaches(turn, at: bern, arriving: true)?.map { "\($0.pos)\($0.sectors.joined())" },
            ["1A", "2B", "3C"]
        )

        // a railcar whose coaches all carry the unit's number
        func part(_ p: UInt32, _ type: String, _ s: String, _ seats: UInt32) -> Kante_V1_FormationVehicle {
            vehicle(p, [(bern, s)], evn: "94 85 7 526 803-2", type: type) {
                $0.seatsSecond = seats; $0.fromUic = bern; $0.toUic = olten
            }
        }
        var unit = Kante_V1_Formation()
        unit.stops = stops([(bern, []), (olten, [])])
        unit.vehicles = [
            part(1, "Bt526 AKL(F)", "C", 56),
            part(2, "Re526 AKL(.)", "C", 0),
            part(3, "B526 AKL(F)", "B,C", 56),
            part(4, "ABt526 AKL(F)", "B", 34)
        ]
        let u = try XCTUnwrap(F.coaches(unit, at: bern, toUic: olten))
        XCTAssertEqual(
            u.map { "\($0.pos)\($0.kind.rawValue.prefix(1))\($0.sectors.joined())" },
            ["1cC", "2lC", "3cBC", "4cB"]
        )
        XCTAssertEqual(Set(u.map(\.id)).count, 4)

        func leg(_ p: UInt32, _ evn: String, _ from: String, _ to: String,
                 _ at: [(String, String)]) -> Kante_V1_FormationVehicle
        {
            vehicle(p, at, evn: evn) { $0.seatsSecond = 80; $0.fromUic = from; $0.toUic = to }
        }
        var two = Kante_V1_Formation()
        two.stops = stops([(bern, []), (olten, []), (zurich, [])])
        two.vehicles = [
            leg(1, "a", bern, olten, [(bern, "A"), (olten, "A"), (zurich, "A")]), leg(
                2,
                "b",
                bern,
                olten,
                [(bern, "B"), (olten, "B"), (zurich, "B")]
            ),
            leg(1, "c", olten, zurich, [(bern, "A"), (olten, "A"), (zurich, "C")]), leg(
                2,
                "d",
                olten,
                zurich,
                [(bern, "B"), (olten, "B"), (zurich, "D")]
            ),
            leg(3, "a", olten, zurich, [(olten, "C"), (zurich, "E")]), leg(
                4,
                "b",
                olten,
                zurich,
                [(olten, "D"), (zurich, "F")]
            ),
        ]
        XCTAssertEqual(F.coaches(two, at: bern)?.map { $0.id + $0.sectors.joined() }, ["aA", "bB"])
        XCTAssertEqual(
            F.coaches(two, at: zurich, arriving: true)?.map { $0.id + $0.sectors.joined() },
            ["cC", "dD", "aE", "bF"]
        )
        XCTAssertEqual(F.coaches(two, at: bern, toUic: zurich)?.map(\.reaches), [nil, nil])
    }

    private func short() -> Kante_V1_Formation {
        func v(
            _ p: UInt32,
            _ kind: String,
            _ from: String,
            _ to: String,
            _ at: [(String, String)],
            _ set: (inout Kante_V1_FormationVehicle) -> Void = { _ in }
        ) -> Kante_V1_FormationVehicle {
            vehicle(p, at, type: "") { $0.shortKind = kind; $0.fromUic = from; $0.toUic = to; set(&$0) }
        }
        let far = "8507492"
        var f = Kante_V1_Formation()
        f.stops = stops([
            (bern, [(1, 2, "Spiez"), (3, 4, "Interlaken Ost")]),
            (thun, [(3, 4, "Interlaken Ost"), (1, 2, "Spiez")]),
            (spiez, []),
            (far, [])
        ])
        f.vehicles = [
            v(1, "LK", bern, spiez, [(bern, "A"), (thun, "E")]),
            v(2, "1", bern, spiez, [(bern, "A"), (thun, "E")]) { $0.number = 11 },
            v(3, "2", bern, spiez, [(bern, "B"), (thun, "D")]) {
                $0.number = 12; $0.wheelchair = true; $0.lowFloor = true
            }, v(
                4,
                "2",
                bern,
                spiez,
                [(bern, "B"), (thun, "D")]
            ) { $0.number = 13 },
            v(1, "2", spiez, far, [(spiez, "A")]) { $0.number = 13 },
            v(2, "2", spiez, far, [(spiez, "A")]) {
                $0.number = 12; $0.closed = true; $0.wheelchair = true; $0.lowFloor = true
            },
        ]
        return f
    }

    func testShortFormations() throws {
        let sb = try XCTUnwrap(F.coaches(short(), at: bern, toUic: thun))
        XCTAssertEqual(
            sb.map { "\($0.pos)\($0.sectors.joined())\($0.classes?.rawValue ?? 0)\($0.kind.rawValue.prefix(1))" },
            ["1A0l", "2A1c", "3B2c", "4B2c"]
        )
        XCTAssertEqual(sb.map(\.id), ["pos:1", "no:11", "no:12", "no:13"])
        XCTAssertEqual(sb.map(\.goesTo), ["Spiez", "Spiez", "Interlaken Ost", "Interlaken Ost"])
        XCTAssertEqual(F.coachesFor(sb, travelClass: 1, wheelchair: false).picks, [1])
        XCTAssertTrue(sb[2].wheelchair && sb[2].lowFloor && sb[1].length == 26.5 && sb[0].length == 18.5)
        XCTAssertEqual(
            F.coaches(short(), at: thun)?.map { $0.id + $0.sectors.joined() },
            ["pos:1E", "no:11E", "no:12D", "no:13D"]
        )
        XCTAssertEqual(F.coaches(short(), at: spiez)?.map { $0.id + ($0.closed ? "-" : "") }, ["no:13", "no:12-"])
        var all = Kante_V1_Formation()
        all.vehicles = ["12", "FA", "K", "CC", "WL", "WR", "W1", "W2", "D", "?"].enumerated().map { i, k in vehicle(
            UInt32(i + 1),
            [("1", "A")],
            type: ""
        ) { $0.shortKind = k } }
        XCTAssertEqual(F.coaches(all, at: "1")?.map { "\($0.kind.rawValue):\($0.classes?.rawValue ?? 0)" },
                       [
                           "coach:12",
                           "coach:2",
                           "other:0",
                           "sleeper:2",
                           "sleeper:0",
                           "restaurant:0",
                           "restaurant:1",
                           "restaurant:2",
                           "luggage:0",
                           "other:0"
                       ])
    }

    private static let trip = #"""
    {"status":"available","stops":[
     {"station":{"id":"8507493"},"destinations":[{"id":"8500010","name":"Basel SBB","fromPosition":1,"toPosition":4}],"coaches":[
      {"position":1,"sector":"A","number":null,"type":"locomotive","classes":[],"offers":[],"closed":false},
      {"position":2,"sector":"B","number":"1","type":"coach","classes":[1],"offers":["wheelchair","business"],"closed":false},
      {"position":3,"sector":"C","number":"2","type":"coach","classes":[2],"offers":[],"closed":false},
      {"position":4,"sector":"D","number":"3","type":"family","classes":[2],"offers":[],"closed":false}]},
     {"station":{"id":"8507000"},"coaches":[
      {"position":1,"sector":"A","number":"3","type":"family","classes":[2]},{"position":2,"sector":"B","number":"2","type":"coach","classes":[2]},
      {"position":3,"sector":"C","number":"1","type":"coach","classes":[1],"offers":["wheelchair"]},{"position":4,"sector":"D","number":null,"type":"locomotive","classes":[]},
      {"position":5,"sector":"E","number":"9","type":"parked","classes":[]}],
      "destinations":[{"id":"8500010","name":"Basel SBB","fromPosition":1,"toPosition":3},{"id":"8501609","name":"Brig","fromPosition":4,"toPosition":5}]},
     {"station":{"id":"8500010"},"coaches":[{"position":1,"sector":"D","number":"3","type":"family","classes":[2]},{"position":2,"sector":"C","number":"2","type":"coach","classes":[2]},
      {"position":3,"sector":"B","number":"1","type":"coach","classes":[1]}]}]}
    """#

    func testFormationByTrip() throws {
        let stops = try JSONDecoder().decode(F.TripAnswer.self, from: Data(Self.trip.utf8)).stops
        let a = try XCTUnwrap(F.coaches(trip: stops, at: "8507493", toUic: basel)), b = try XCTUnwrap(F.coaches(
            trip: stops,
            at: bern,
            toUic: basel
        ))
        XCTAssertEqual(
            a.map { "\($0.pos)\($0.sectors.joined())\($0.classes?.rawValue ?? 0)\($0.kind.rawValue.prefix(1))" },
            ["1A0l", "2B1c", "3C2c", "4D2c"]
        )
        XCTAssertEqual(a.map(\.reaches), [true, true, true, true])
        XCTAssertEqual(a.map(\.id), ["pos:1@8507493", "no:1", "no:2", "no:3"])
        XCTAssertTrue(a[1].wheelchair && a[1].business && a[3].family && a[0].length == 18.5 && a[1].length == 26.5)
        XCTAssertEqual(b.map(\.id), ["no:3", "no:2", "no:1", "pos:4@8507000", "no:9"])
        XCTAssertEqual(b.map(\.reaches), [true, true, true, nil, false])
        XCTAssertEqual(b.map(\.goesTo), ["Basel SBB", "Basel SBB", "Basel SBB", "Brig", "Brig"])
        XCTAssertTrue(b[4].closed && b[4].kind == .other)
        XCTAssertEqual(F.coachesFor(b, travelClass: 1, wheelchair: false).picks, [2])
        XCTAssertEqual(F.coaches(trip: stops, at: bern, toUic: "8501609")?.map(\.reaches), [nil, nil, nil, true, true])
        XCTAssertEqual(F.coaches(trip: stops, at: bern, toUic: "8509000")?.map(\.reaches), [nil, nil, nil, nil, nil])
        XCTAssertNil(F.coaches(trip: stops, at: zurich))
        XCTAssertNil(F.coaches(trip: nil, at: bern))
    }

    func testCoachesThatSuit() throws {
        let plain = try XCTUnwrap(F.coaches(answer(), at: bern)).map { c in var c = c; c.goesTo = nil; return c }
        func pos(_ cs: [TrainCoach], _ cls: Int, _ w: Bool = false) -> [Int] {
            F.coachesFor(
                cs,
                travelClass: cls,
                wheelchair: w
            ).picks.map { cs[$0].pos }
        }
        XCTAssertEqual(pos(plain, 1), [2, 6])
        XCTAssertEqual(pos(plain, 2), [4, 6])
        XCTAssertEqual(pos(plain, 2, true), [4])
        XCTAssertEqual(
            F.coachesFor(plain.filter { $0.classes == .second && $0.kind == .coach }, travelClass: 1, wheelchair: false)
                .missing,
            .travelClass
        )
        XCTAssertEqual(F.coachesFor(plain, travelClass: 1, wheelchair: true).missing, .wheelchair)
        let toBasel = try XCTUnwrap(F.coaches(answer(basel: true), at: bern, toUic: basel)),
            toOlten = try XCTUnwrap(F.coaches(
                answer(basel: true),
                at: bern,
                toUic: olten
            ))
        XCTAssertEqual(toBasel.map(\.reaches), [false, false, false, true, true, true])
        XCTAssertEqual([pos(toBasel, 2), pos(toBasel, 1), pos(toOlten, 1)], [[4, 6], [6], [2, 6]])
        let unknown = try XCTUnwrap(F.coaches(answer(basel: true), at: bern, toUic: zurich))
        XCTAssertTrue(unknown.allSatisfy { $0.reaches == nil })
        XCTAssertEqual(F.coachesFor(unknown, travelClass: 2, wheelchair: false).missing, .portion)
    }

    func testPickCoach() {
        typealias C = CoachPlan.Candidate
        let inf = Double.infinity
        for (list, want) in [
            ([C(id: "a", inS: 100, outS: 50), C(id: "b", inS: 60, outS: 60), C(id: "c", inS: 30, outS: 200)], "b"),
            ([C(id: "a", inS: 100), C(id: "b", inS: 60)], "b"), (
                [C(id: "a", inS: 10, outS: inf), C(id: "b", inS: 60, outS: 60)],
                "b"
            ),
            ([C(id: "a", inS: inf, outS: 1)], nil), (
                [C(id: "a", inS: 50, outS: 50), C(id: "b", inS: 40, outS: 60)],
                "b"
            ), ([C(id: "a")], "a"),
        ] as [([C], String?)] { XCTAssertEqual(CoachPlan.pick(list), want) }
    }

    // MARK: - Where answers come from

    /// An engine that answers as told and counts the questions.
    nonisolated private final class Engine: TrainEngine, @unchecked Sendable {
        var isOff = false
        private let lock = NSLock() // (asked from several tasks at once)
        private(set) var asked = 0
        var answer: Result<Kante_V1_Formation, Error> = .failure(URLError(.timedOut))
        func formation(evu: String, day: String,
                       train: String) async throws -> Kante_V1_Formation
        {
            try lock
                .withLock { asked += 1; return try answer.get() }
        }
    }
    nonisolated private final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var time = Date(timeIntervalSince1970: 1_797_000_000 - 3600)
        var now: Date { get { lock.withLock { time } } set { lock.withLock { time = newValue } } }
    }
    nonisolated private final class Web: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var asked: [URL] = []
        var answers: [String: (String, Int)] = [:]
        func get(_ url: URL) throws -> (Data, Int) {
            try lock.withLock {
                asked.append(url)
                guard let a = answers[url.lastPathComponent] else { throw URLError(.notConnectedToInternet) }
                return (Data(a.0.utf8), a.1)
            }
        }
    }
    private let engine = Engine(), web = Web(), clock = Clock()
    private func store() -> TrainFormationStore {
        TrainFormationStore(
            engine: engine,
            now: { [clock] in clock.now },
            get: { [web] in try web.get($0) }
        )
    }
    private func train(_ number: String, operator op: String = "SBB", trip: String? = nil,
                       to: String? = nil) -> StationTrain
    {
        StationTrain(
            id: "t\(number)",
            mode: .train,
            role: .board,
            board: .init(uic: bern, ref: "7", sectors: "A-D"),
            alight: .init(uic: to ?? olten, ref: "7"),
            number: number,
            trip: trip,
            operatorName: op,
            line: "IC8",
            day: "2026-12-10",
            departure: 1_797_000_000
        )
    }

    func testOccupancyFromTheEngineElseTheStationBoard() async throws {
        let at = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_797_000_000))
        web.answers["stationboard"] = (
            #"{"stationboard":[{"name":"20900","stop":{"departure":"\#(at)","prognosis":{"capacity1st":1,"capacity2nd":3}}}]}"#,
            200
        )
        var known = train("900", operator: "Unknown Railway")
        known.occupancy = TrainCrowd(first: 2)
        let s = store()
        let a = await s.load(known)
        XCTAssertEqual(a.crowd, TrainCrowd(first: 2))
        XCTAssertEqual(a.missing, .operatorUnknown)
        XCTAssertEqual(a.sectors, ["A", "B", "C", "D"])
        XCTAssertTrue(web.asked.isEmpty)
        let b = await s.load(train("20900", operator: "Unknown Railway"))
        XCTAssertEqual(b.crowd, TrainCrowd(first: 1, second: 3, fromBoard: true))
        XCTAssertEqual(web.asked.count, 1)
        let q = try XCTUnwrap(web.asked[0].query(percentEncoded: false))
        XCTAssertTrue(q.contains("id=8507000&datetime=2026-12-11 "), q)
        let none = await s.load(train("4711", operator: "Unknown Railway"))
        XCTAssertNil(none.crowd)
        web.answers = [:]
        let down = await s.load(train("4712", operator: "Unknown Railway"))
        XCTAssertTrue(down.retry)
    }

    /// A train without a number is found on the board by its line, platform and minute; without all three nothing is guessed.
    func testCrowdingOfATrainWithoutANumber() async throws {
        let at = Date(timeIntervalSince1970: 1_797_000_000), time = ISO8601DateFormatter().string(from: at)
        func entry(_ category: String, _ line: String, _ platform: String, _ level: Int) -> String {
            #"{"name":"20900","category":"\#(category)","number":"\#(line)","stop":{"departure":"\#(time)","platform":"\#(platform)","prognosis":{"capacity2nd":\#(level)}}}"#
        }
        web.answers["stationboard"] = (
            "{\"stationboard\":[\(entry("IC", "6", "7", 1)),\(entry("IC", "8", "4", 2)),\(entry("IC", "8", "7!", 3))]}",
            200
        )
        let s = store(), bern = bern
        func crowd(_ line: String, _ platform: String, number: String = "", later: Double = 0) async throws -> Int? {
            try await s.crowd(
                uic: bern,
                number: number,
                line: line,
                platform: platform,
                departure: at.addingTimeInterval(later)
            )?.second
        }
        let here = try await crowd("IC8", "7AB"), other = try await crowd("IC 8", "4")
        XCTAssertEqual(here, 3); XCTAssertEqual(other, 2)
        let nowhere = try await crowd("IC8", ""), noLine = try await crowd("", "7"), later = try await crowd(
            "IC8",
            "7",
            later: 120
        )
        XCTAssertNil(nowhere); XCTAssertNil(noLine); XCTAssertNil(later)
        let numbered = try await crowd("IC8", "7", number: "4711")
        XCTAssertNil(numbered, "a number that is not on the board is another train")

        // two of one line in the same minute: each its own answer
        func shown(_ platform: String) async -> Int? {
            var t = train("", operator: "Unknown Railway")
            (t.board.ref, t.departure) = (platform, at.timeIntervalSince1970)
            return await s.load(t).crowd?.second
        }
        let seven = await shown("7"), four = await shown("4")
        XCTAssertEqual(seven, 3); XCTAssertEqual(four, 2)
    }

    // MARK: - How long and how many answers are kept

    /// Counts how often each question is worked out.
    private actor Asked {
        private(set) var times: [String: Int] = [:]
        func ask(_ id: String) -> String {
            times[id, default: 0] += 1; return id
        }
    }
    private func ask(_ cache: AnswerCache<String>, _ id: String, of asked: Asked, keep: TimeInterval = 100) async {
        let v = await cache.value(id, keep: { _ in keep }) { await asked.ask(id) }
        XCTAssertEqual(v, id)
    }

    func testAnswersWhoseTimeIsOverGo() async {
        let cache = AnswerCache<String>(now: { [clock] in clock.now }), asked = Asked()
        await ask(cache, "short", of: asked, keep: 10)
        await ask(cache, "long", of: asked, keep: .infinity)
        await ask(cache, "none", of: asked, keep: 0)
        var n = await cache.count
        XCTAssertEqual(n, 2)
        clock.now += 11
        await ask(cache, "new", of: asked)
        n = await cache.count
        XCTAssertEqual(n, 2, "the short one is gone without having been asked for")
        await ask(cache, "long", of: asked)
        let times = await asked.times
        XCTAssertEqual(times["long"], 1)
    }

    func testOfTooManyAnswersTheOneNotUsedForTheLongestGoes() async {
        let cache = AnswerCache<String>(limit: 2, now: { [clock] in clock.now }), asked = Asked()
        for id in ["a", "b", "a", "c", "a", "b"] { await ask(cache, id, of: asked) }
        let times = await asked.times, n = await cache.count
        XCTAssertEqual(times, ["a": 1, "b": 2, "c": 1])
        XCTAssertEqual(n, 2)
    }

    /// One that took long is not thrown away as it comes, however many others were asked for meanwhile.
    func testAnAnswerThatTookLongIsKept() async {
        let cache = AnswerCache<String>(limit: 2, now: { [clock] in clock.now }), asked = Asked()
        let (told, tell) = AsyncStream<Void>.makeStream()
        let slow = Task { await cache.value("slow", keep: { _ in 100 }) { for await _ in
                told { break }; return await asked.ask("slow")
        } }
        while await cache.count < 1 { await Task.yield() }
        for id in ["a", "b", "a", "b"] { await ask(cache, id, of: asked) }
        tell.yield(); tell.finish()
        _ = await slow.value
        await ask(cache, "slow", of: asked)
        let times = await asked.times, n = await cache.count
        XCTAssertEqual(times, ["slow": 1, "a": 1, "b": 1])
        XCTAssertEqual(n, 2)
    }

    /// Letting go: the answers go; a question still open is not asked twice, and its answer is kept.
    func testLettingGoKeepsWhatIsWaitedFor() async {
        let cache = AnswerCache<String>(limit: 1, now: { [clock] in clock.now }), asked = Asked()
        await ask(cache, "done", of: asked)
        let (told, tell) = AsyncStream<Void>.makeStream()
        let first = Task { await cache.value("open", keep: { _ in 100 }) { for await _ in
                told { break }; return await asked.ask("open")
        } }
        while await cache.count < 2 { await Task.yield() }
        await cache.letGo()
        var n = await cache.count
        XCTAssertEqual(n, 1)
        let second = Task { await cache.value("open", keep: { _ in 100 }) { await asked.ask("open") } }
        tell.yield(); tell.finish()
        _ = await (first.value, second.value)
        await ask(cache, "open", of: asked)
        await ask(cache, "done", of: asked)
        let times = await asked.times
        XCTAssertEqual(times, ["open": 1, "done": 2])
        await cache.letGo()
        n = await cache.count
        XCTAssertEqual(n, 0)
    }

    func testTheStoreLetsGoOfItsAnswers() async {
        engine.answer = .success(answer())
        let s = store()
        for _ in 0 ..< 2 { _ = await s.formation(of: train("1")) }
        XCTAssertEqual(engine.asked, 1)
        await s.letGo()
        _ = await s.formation(of: train("1"))
        XCTAssertEqual(engine.asked, 2)
    }

    func testFormationFromTheEngineElseByTrip() async {
        engine.answer = .success(answer())
        let s = store()
        let a = await s.load(train("1", trip: "ojp:1"))
        XCTAssertEqual(a.coaches?.count, 6)
        XCTAssertNil(a.missing)
        XCTAssertFalse(web.asked.contains { $0.lastPathComponent == "formation" })
        _ = await s.formation(of: train("1"))
        XCTAssertEqual(engine.asked, 1)
        clock.now += 181
        _ = await s.formation(of: train("1"))
        XCTAssertEqual(engine.asked, 2)

        // the engine has none: transport.opendata.ch by the trip's id
        engine.answer = .failure(KanteError.status(KanteError.notFound, message: nil))
        web.answers["formation"] = (Self.trip, 200)
        let b = await s.load(train("2", trip: "ch:1:sjyid:1+2", to: basel))
        XCTAssertEqual(b.coaches?.count, 5)
        XCTAssertTrue(web.asked.contains { $0.absoluteString.contains("sjyid:1%2B2") }, "a plus sign stays one")
        // no trip known: says that there is none
        let c = await s.load(train("3"))
        XCTAssertEqual(c.missing, .noFormation)
        XCTAssertFalse(c.missing == .failed)
    }

    func testWhyThereIsNoFormation() async {
        let s = store()
        func missing(_ t: StationTrain) async -> TrainShown.Missing? {
            await s.load(t).missing
        }
        var m = await missing(train("10"))
        XCTAssertEqual(m, .failed)
        engine.answer = .failure(KanteError.status(KanteError.failedPrecondition, message: nil))
        m = await missing(train("11"))
        XCTAssertEqual(m, .nokey)
        engine.answer = .failure(KanteError.status(KanteError.notFound, message: nil))
        // published at 16:08 for a train that leaves at 15:40: the feed's six hours too late
        let dep = ISO8601DateFormatter().date(from: "2026-12-11T13:08:00+01:00")!
        web.answers["formation"] = (#"{"status":"pending","availableFrom":"2026-12-11T16:08:00+0100"}"#, 200)
        clock.now = dep.addingTimeInterval(-4 * 3600)
        var t = train("12", trip: "x")
        t.departure = dep.timeIntervalSince1970
        let p = await s.load(t)
        XCTAssertEqual(p.missing, .pending)
        XCTAssertEqual(p.availableFrom, dep.addingTimeInterval(-3 * 3600))
        web.answers["formation"] = (#"{"status":"unsupported"}"#, 200)
        m = await missing(train("13", operator: "Nowhere Rail", trip: "y"))
        XCTAssertEqual(m, .operatorUnknown)
        web.answers["formation"] = ("", 404)
        m = await missing(train("14", trip: "z"))
        XCTAssertEqual(m, .noFormation)
        var tram = train("15")
        tram.mode = .tram
        m = await missing(tram)
        XCTAssertEqual(m, .operatorUnknown)
    }

    func testWhenAFormationIsPublished() {
        let dep = TrainFormationStore.parse("2026-12-11T13:08:00+01:00")!.timeIntervalSince1970
        func from(_ s: String?, _ d: Double?) -> Date? {
            TrainFormationStore.publishedFrom(
                TrainFormationStore.parse(s),
                departure: d
            )
        }
        func at(_ h: String) -> Date? {
            TrainFormationStore.parse("2026-12-11T\(h):08:00+0100")
        }
        XCTAssertEqual(from("2026-12-11T16:08:00+0100", dep), at("10"))
        XCTAssertEqual(from("2026-12-11T10:08:00+0100", dep), at("10"))
        XCTAssertEqual(from("2026-12-11T16:08:00+0100", nil), at("16"))
        XCTAssertNil(from("2026-12-11T23:00:00+0100", dep))
        XCTAssertNil(from(nil, dep))
        XCTAssertNil(from("nonsense", dep))
    }

    // MARK: - Trains that divide

    private func divided(_ goals: String) throws -> [TrainCoach]? {
        let json = #"{"status":"available","stops":[{"station":{"id":"8507000"},"coaches":[{"position":1,"sector":"A","type":"coach","classes":[2]},{"position":2,"sector":"B","type":"coach","classes":[2]},{"position":3,"sector":"B","type":"coach","classes":[2]},{"position":4,"sector":"C","type":"coach","classes":[2]}],"destinations":[\#(goals)]}]}"#
        var t = train("1083")
        t.section = "Domodossola (I)"
        t.through = false
        return TrainFormationStore.coaches(
            .init(trip: try JSONDecoder().decode(F.TripAnswer.self, from: Data(json.utf8)).stops),
            at: t
        ).coaches
    }

    func testThePartOfADividingTrain() throws {
        let known =
            try XCTUnwrap(
                divided(
                    #"{"fromPosition":1,"toPosition":2,"name":"Zweisimmen"},{"fromPosition":3,"toPosition":4,"name":"Domodossola"}"#
                )
            )
        XCTAssertEqual(F.coachesFor(known, travelClass: 2, wheelchair: false).picks, [2, 3])
        XCTAssertEqual(F.sectionSectors(known), ["C"], "not the sector both parts stand in")
        let unknown = try XCTUnwrap(divided(""))
        XCTAssertEqual(F.coachesFor(unknown, travelClass: 2, wheelchair: false).missing, .portion)
        XCTAssertEqual(F.sectionSectors(unknown), [])
    }

    func testAChainAsksAgainOnceItsFormationIsBack() async throws {
        actor Asked {
            var n = 0; var fails = true; func ask() -> Bool {
                n += 1; return fails
            }; func mend() {
                fails = false
            }
        }
        let asked = Asked(), clock = clock, f = answer()
        let planner = CoachPlanner(now: { clock.now }, formation: { t in
            if t.number == "2", await asked.ask() { return .init(missing: .failed) }
            return .init(formation: f)
        }, loadModel: { _ in nil })
        var a = train("1"), b = train("2")
        a.chain = [a, b]; b.chain = a.chain
        let settings = CoachPlanner.Settings()
        let first = await planner.plan(a, settings), second = await planner.plan(b, settings)
        XCTAssertNotNil(first?.coachID)
        XCTAssertNil(second)
        let n = await asked.n
        _ = await planner.plan(a, settings)
        let again = await asked.n
        XCTAssertEqual(n, again, "not asked again at once")
        await asked.mend()
        clock.now += 4
        let back = await planner.plan(b, settings)
        XCTAssertNotNil(back?.coachID)
    }
}
