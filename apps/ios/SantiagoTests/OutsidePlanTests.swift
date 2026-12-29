// LOGIC_TEST
import CoreLocation
import Foundation
import SwiftProtobuf
import Testing
@testable import Santiago

/// The watch's own planning against the iPhone's: what it asks, and that of the same answer it says the same (`JourneyTimeline`, `OutsideJourney(followed:)`).
struct OutsidePlanTests {
    private let bern = WatchSpot(latitude: 46.94881, longitude: 7.43912),
                zurich = WatchSpot(latitude: 47.37819, longitude: 8.54021, station: "st:Parentch:1:sloid:3000")
    private let now = Double(Fx.noon)

    // MARK: What is asked

    private func read(_ w: PbWriter) throws -> Kante_V1_PlanRequest {
        try Kante_V1_PlanRequest(serializedBytes: Data(w.bytes))
    }
    private func app(_ from: WatchSpot, _ to: WatchSpot, _ options: Kante_V1_PlanOptions = .init(), at: Double? = nil,
                     lessOutside: Bool = false) -> Kante_V1_PlanRequest
    {
        var r = JourneyPlanning.request(
            from: .init(latitude: from.latitude, longitude: from.longitude),
            fromStation: from.station,
            to: .init(latitude: to.latitude, longitude: to.longitude),
            toKanteID: to.station,
            at: at.map(Date.init(timeIntervalSince1970:)),
            arriveBy: false,
            options: options
        )
        r.choose = JourneyPlanning.choose(lessOutside: lessOutside, wanted: nil)
        return r
    }

    @Test func itAsksWhatTheAppAsks() throws {
        let options = Kante_V1_PlanOptions.with {
            $0.walkSpeed = 1.35
            $0.stairs = .avoid
            $0.wheelchair = false
            $0.maxWalkMin = 25
            $0.transferMarginS = -60
            $0.modes = [.rail, .bus]
        }
        let door = WatchSpot(latitude: -33.8568123, longitude: -151.2153049), odd = WatchSpot(
            latitude: 47,
            longitude: 8,
            station: "x"
        ),
            start = WatchSpot(latitude: 46.9, longitude: 7.4, station: "st:Parentch:1:sloid:7000")
        for (from, to) in [(bern, zurich), (bern, door), (door, bern), (start, zurich), (start, door), (bern, odd)] {
            for time in [nil, now, now + 0.6] {
                let bytes = try options.serializedData()
                #expect(try read(OutsidePlan.request(from: from, to: to, options: bytes, time: time)) == app(
                    from,
                    to,
                    options,
                    at: time
                ))
                #expect(try read(OutsidePlan.request(from: from, to: to, options: bytes, lessOutside: true)) ==
                    app(from, to, options, lessOutside: true))
            }
        }
        let bare = try read(OutsidePlan.request(from: bern, to: zurich, options: Data()))
        #expect(!bare.hasOptions && bare.hasChoose && !bare.hasTime && bare.to.id == zurich.station)
        // Where no place is, it asks something all the same.
        let nowhere = WatchSpot(latitude: .nan, longitude: 1e30)
        let r = try read(OutsidePlan.request(from: nowhere, to: nowhere, options: Data(), time: -.infinity))
        #expect(r.from.pos.latE7 == 0 && r.from.pos.lonE7 == .max && r.time == 0)
    }

    // MARK: What it answers

    /// The same by the app's own reading.
    private func app(_ res: Kante_V1_PlanResponse, _ name: String) -> OutsidePlan.Answer {
        guard let r = JourneyPlanning.chosen(res, request: .init()) else { return .init() }
        let ways = r.list.compactMap { j -> OutsideJourney? in
            let t = JourneyTimeline(j, destination: name)
            guard var way = OutsideJourney(followed: t) else { return nil }
            (way.id, way.asOf, way.exact) = (j.id, res.realtime ? now : nil, t.start)
            return way
        }
        let walk = r.walk.map { w in
            let t = JourneyTimeline(w, destination: name)
            return OutsidePlan.Walk(leave: t.start, arrive: t.end, metres: w.walks.reduce(0) { $0 + Int($1.distanceM) })
        }
        return .init(ways: ways, walk: walk, best: ways.contains { $0.id == r.best.id } ? r.best.id : nil)
    }
    private func mine(_ res: Kante_V1_PlanResponse, _ name: String) throws -> OutsidePlan.Answer {
        try OutsidePlan.answer([UInt8](res.serializedData())[...], name: name, now: now)
    }
    private func same(_ res: Kante_V1_PlanResponse, _ what: String) throws -> OutsidePlan.Answer {
        let a = app(res, "Zu Hause"), m = try mine(res, "Zu Hause")
        #expect(a.best == m.best && a.walk == m.walk && a.ways.count == m.ways.count, "\(what): \(a) | \(m)")
        for (x, y) in zip(a.ways, m.ways) where x != y {
            for (p, q) in zip(x.rides, y.rides) where p != q { Issue.record("\(what): \(p) | \(q)") }
            var (x, y) = (x, y)
            (x.rides, y.rides) = ([], [])
            #expect(x == y, "\(what)")
        }
        return m
    }

    /// Beside this file, or where scripts/test-logic.sh says that the app's resources are.
    private static func file(_ name: String) throws -> Data {
        let app = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            .map { URL(fileURLWithPath: $0 + "/../../..") }
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("..")
        return try Data(contentsOf: app.appendingPathComponent("../../shared/example-trips/\(name)")
            .standardizedFileURL)
    }
    private struct Made: Decodable { let examples: [String] }
    private func examples() throws -> [(name: String, answer: Kante_V1_PlanResponse)] {
        try JSONDecoder().decode(Made.self, from: Self.file("made.json")).examples.compactMap { name in
            guard let d = try? Self.file("\(name)/answer-1.bin") else { return nil }
            return (name, try Kante_V1_PlanResponse(serializedBytes: d))
        }
    }

    @Test func itSaysTheSameOfTheExampleTrips() throws {
        var ways = 0, rides: [OutsideJourney.Ride] = [], walks = 0
        for (name, answer) in try examples() {
            let a = try same(answer, name)
            #expect(!a.isEmpty, "\(name)")
            ways += a.ways.count
            rides += a.ways.flatMap(\.rides)
            walks += a.walk == nil ? 0 : 1
        }
        #expect(ways > 80 && walks > 0)
        // (what there is to tell apart is in them)
        #expect(Set(rides.map(\.kind)).count == 3) // (no ride that does not run: the engine offers none)
        #expect(rides.contains { $0.planned != nil } && rides.contains { $0.late > 0 } && rides
            .contains { $0.ask == nil })
        #expect(rides.filter { $0.ask != nil }.count > 100)
    }

    /// Whatever may stand in an answer, more of it than the engine would send.
    @Test func itSaysTheSameOfAnyJourney() throws {
        var d = Dice(state: 7), rides: [OutsideJourney.Ride] = []
        for n in 0 ..< 3000 { rides += try same(answer(&d), "\(n)").ways.flatMap(\.rides) }
        #expect(Set(rides.compactMap(\.trouble)).count == 3 && rides.contains { $0.skipsBoth == true })
        #expect(rides.contains { $0.lacksS != nil } && rides.contains { $0.isMissed == true && $0.lacksS == nil })
    }

    /// Bern – Olten – Zürich with four minutes to change, from 12:05:40 on foot.
    private func change(_ level: Kante_V1_ChangeLevel) throws -> OutsideJourney {
        func ride(_ id: String, _ a: String, _ dep: UInt32, _ b: String, _ arr: UInt32) -> Kante_V1_Leg {
            Fx.ride(id, line: Fx.ic, headsign: "", from: Fx.call(1, a, dep: dep), to: Fx.call(2, b, arr: arr))
        }
        var j = Fx.journey("a", [
            Fx.walk(.access, dep: Fx.at(5, 40), arr: Fx.at(9), metres: 250),
            ride("t1", "Bern", Fx.at(10), "Olten", Fx.at(36)),
            ride("t2", "Olten", Fx.at(40), "Zürich HB", Fx.at(72))
        ])
        j.said.leave = Fx.at(5, 40)
        j.said.changes = [.with { $0.level = level }]
        let answer = Kante_V1_PlanResponse.with { r in
            r.journeys = [j]
            r.choice.offers = [.with { $0.id = "a" }]
            r.choice.best = "a"
        }
        return try #require(try same(answer, "\(level)").ways.first)
    }

    /// The engine knows how long the way there is: what it says counts, also where the two times alone would do.
    @Test func aChangeIsMissedWhereTheEngineSaysSo() throws {
        #expect(try change(.missed).off(now) == .missed(1) && change(.missed).isMissed(1, now: now))
        for level in [Kante_V1_ChangeLevel.ok, .tight, .unspecified] { #expect(try change(level).off(now) == nil) }
    }

    @Test func whenToSetOutIsKnownToTheSecond() throws {
        let j = try change(.ok)
        #expect(j.leave == now + 300 && j.goesAt == now + 340)
        #expect(!j.hasLeft(now + 370) && j.hasLeft(now + 371))
    }

    private struct Dice {
        var state: UInt64
        mutating func below(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % n
        }
        mutating func one(in n: Int) -> Bool {
            below(n) == 0
        }
        mutating func of<T>(_ all: [T]) -> T {
            all[below(all.count)]
        }
    }
    private func answer(_ d: inout Dice) -> Kante_V1_PlanResponse {
        .with { r in
            r.realtime = !d.one(in: 3)
            r.journeys = (0 ..< d.below(4)).map { journey("j\($0)", &d) }
            if d.one(in: 3) {
                r.walkOnly = Fx.journey("walk", [walk(.direct, at: Fx.at(d.below(30), d.below(60)), &d)])
            }
            let ids = r.journeys.map(\.id)
            r.choice.offers = ids.reversed().filter { _ in !d.one(in: 6) }.map { id in .with { $0.id = id } }
            if let best = r.choice.offers.last?.id ?? (r.hasWalkOnly ? "walk" : nil) { r.choice.best = best }
        }
    }
    private func walk(_ kind: Kante_V1_WalkKind, at dep: UInt32, _ d: inout Dice) -> Kante_V1_Leg {
        .with { l in
            l.walk.kind = kind
            l.walk.dep = dep
            l.walk.durationS = Int32(d.of([0, 0, 12, 29, 31, 95, 400, 1300]))
            l.walk.distanceM = UInt32(d.of([0, 0, 9, 10, 60, 900]))
            l.walk.arr = dep + UInt32(l.walk.durationS)
            if d.one(in: 4) { l.walk.steps = [.with { $0.text = "Lift" }] }
            if d.one(in: 3) { l.walk.door.kind = .main }
        }
    }
    private func journey(_ id: String, _ d: inout Dice) -> Kante_V1_Journey {
        let lines = [
            Fx.line("S3", category: "S", mode: .rail),
            Fx.line("IC 8", category: "IC", mode: .rail),
            Fx.line("", category: "RE", mode: .rail),
            Fx.line("10", category: "B", mode: .bus),
            Fx.line("9", category: "T", mode: .tram),
            Fx.line("CC", category: "CC", mode: .rack),
            Fx.line("3", category: "BAT", mode: .boat),
            Fx.line("M2", category: "M", mode: .metro),
            Fx.line("5|a b", category: "XY", mode: .onDemand),
            Fx.line("x", category: "", mode: .unspecified)
        ]
        let labels = ["", "7", "7AB", "7 A-D", "Kante H", "H", "12"], ids = [
            "st:Parentch:1:sloid:7000",
            "st:ch:1:sloid:30",
            "x:1",
            "st:a|b",
            "st:a b"
        ]
        var t = Fx.at(d.below(40), d.below(60)), legs: [Kante_V1_Leg] = []
        if !d.one(in: 3) { legs.append(walk(.access, at: t, &d)); t += legs[0].walk.arr - t + UInt32(d.below(90)) }
        for n in 0 ..< 1 + d.below(3) {
            if n > 0, !d.one(in: 3) { legs.append(walk(.transfer, at: t, &d)); t = legs[legs.count - 1].walk.arr }
            let dep = t + UInt32(d.below(400)), arr = dep + UInt32(60 + d.below(4000))
            var a = Fx.call(
                1,
                "Bern",
                id: d.of(ids),
                label: d.of(labels),
                sectors: d.one(in: 4) ? d.of(["AB", "C", "", "1"]) : nil,
                dep: d.one(in: 15) ? nil : dep,
                aimedDep: d.one(in: 5) ? nil : dep - UInt32(d.below(500)),
                live: !d.one(in: 3)
            )
            var b = Fx.call(
                9,
                "Olten",
                id: d.of(ids),
                label: d.of(labels),
                arr: d.one(in: 15) ? nil : arr,
                aimedArr: arr - UInt32(d.below(500)),
                live: !d.one(in: 3)
            )
            if d.one(in: 40) { a.clearQuay() }
            if d.one(in: 40) { b.clearQuay() }
            let via = d.one(in: 2) ? [Fx.call(4, "Burgdorf", arr: dep + 20, dep: dep + 30)] : []
            legs.append(Fx.ride(
                "t\(n)",
                line: d.of(lines),
                headsign: d.of(["", "Zürich HB"]),
                from: a,
                to: b,
                via: via,
                stay: n > 0 && d.one(in: 2)
            ))
            t = arr
        }
        if !d.one(in: 3) { legs.append(walk(.egress, at: t + UInt32(d.of([0, 0, 45, 300])), &d)) }
        var j = Fx.journey(id, legs)
        if d.one(in: 6) { return j } // (as the engine would say it)
        if d.one(in: 5) { j.clearSaid(); return j }
        j.said = .with { s in
            s.leave = UInt32(max(
                0,
                Int(j.dep) + d.of([0, 0, 60, 200]) - d.of([0, 30])
            )) // (a first ride may have no time)
            s.arrive = j.arr
            if d.one(in: 2) { s.freeAt = t + UInt32(d.below(200)) }
            for (n, l) in legs.enumerated() where l.rideLeg.map({ !$0.stayOnBoard }) ?? false && !d.one(in: 8) {
                s.rides.append(.with { r in
                    r.firstLeg = UInt32(n)
                    r.cancelled = d.one(in: 6)
                    r.board.leftOut = d.one(in: 6)
                    r.alight.leftOut = d.one(in: 6)
                    if d.one(in: 4) { r.board.movedFrom = d.of(["3", "3AB", "Kante A", ""]) }
                    if d.one(in: 4) { r.alight.movedFrom = "99" }
                })
            }
            for _ in 0 ..< d.below(4) {
                let level: Kante_V1_ChangeLevel = d.of([.ok, .tight, .missed, .unspecified])
                s.changes.append(.with { c in
                    c.level = level
                    if !d.one(in: 3) { c.spareS = Int32(d.below(600) - 400) }
                    if d.one(in: 3) { c.stationWalk.spareS = Int32(d.below(600) - 400) }
                })
            }
        }
        return j
    }

    // MARK: Over the line

    private func body(_ message: Data, trailers: String = "grpc-status: 0\r\n") -> Data {
        func frame(_ flag: UInt8, _ d: Data) -> Data {
            Data([flag]) + withUnsafeBytes(of: UInt32(d.count).bigEndian) { Data($0) } + d
        }
        return (message.isEmpty ? Data() : frame(0, message)) + frame(0x80, Data(trailers.utf8))
    }
    private func ok(_ headers: [String: String] = [:]) throws -> HTTPURLResponse {
        try #require(HTTPURLResponse(url: URL(string: OwnServer.address)!, statusCode: 200, httpVersion: nil,
                                     headerFields: ["Content-Type": "application/grpc-web+proto"]
                                         .merging(headers) { $1 }))
    }
    private func load(_ answer: Data, _ headers: [String: String] = [:]) async throws -> OutsidePlan.Answer {
        let response = try ok(headers)
        return try await OutsidePlan.load(
            from: bern,
            to: zurich,
            name: "Zürich HB",
            options: Data(),
            engine: OwnServer.address,
            now: { now },
            send: { r in
                #expect(r.url?
                    .absoluteString == "\(OwnServer.address)/kante.v1.Engine/Plan")
                return (answer, response)
            }
        )
    }

    @Test func itLoadsAPlan() async throws {
        let res = try #require(try examples().first { $0.name == "one-change" }).answer
        let a = try await load(body(try res.serializedData()))
        let best = try #require(a.ways.first { $0.id == a.best })
        #expect(best.rides.count == 2 && best.destination == "Zürich HB" && best.asOf == (res.realtime ? now : nil))
        #expect(a.isLive == res.realtime)
        await #expect(throws: OutsideBoardError.self) {
            try await OutsidePlan.load(from: bern, to: zurich, name: "", options: Data(), engine: "")
        }
    }

    @Test func noWayIsAnAnswerAndAFailureIsNone() async throws {
        #expect(try await load(body(Data(), trailers: "grpc-status: 3\r\n"))
            .isEmpty) // (refused.json: no stop near the destination)
        #expect(try await load(Data(), ["grpc-status": "3"]).isEmpty)
        #expect(try mine(.init(), "").isEmpty)
        for status in [8, 11, 13, 14] {
            await #expect(throws: OutsideBoardError.self) { try await load(body(
                Data(),
                trailers: "grpc-status: \(status)\r\n"
            )) }
        }
        await #expect(throws: OutsideBoardError.self) { try await load(
            Data("<html>".utf8),
            ["Content-Type": "text/html"]
        ) }
        await #expect(throws: OutsideBoardError.self) { try await load(body(Data(count: OutsideBoard.maxBytes))) }
    }

    @Test func aBrokenAnswerIsNoCrash() throws {
        var d = Dice(state: 3)
        let small = try answer(&d).serializedData(), whole = [UInt8](body(small)), message = [UInt8](small)
        #expect(message.count > 300)
        for n in whole
            .indices { #expect(throws: OutsideBoardError.self) { try OutsideBoard.message(in: Array(whole[..<n])) } }
        for n in message.indices { _ = try? OutsidePlan.answer(message[..<n], name: "", now: now) }
        // (a real one too, with ways, stops and steps in it)
        let real = [UInt8](try Self.file("one-change/answer-1.bin"))
        for from in [message, real] {
            for _ in 0 ..< (from.count > 5000 ? 400 : 6000) {
                var b = from
                for _ in 0 ... d.below(4) { b[d.below(b.count)] = UInt8(d.below(256)) }
                guard let a = try? OutsidePlan.answer(b[...], name: "", now: now) else { continue }
                for w in a.ways { _ = (w.turns, w.off(now), w.said(.own, now: now)) }
            }
        }
    }

    /// As much as may come, all of it small things: read in one go, and nothing of it twice.
    @Test func aHugeAnswerIsRead() throws {
        let j = try Kante_V1_PlanResponse.with { r in
            r.journeys = [Fx.journey("a", [Fx.ride("t", line: Fx.line("S3", category: "S", mode: .rail), headsign: "",
                                                   from: Fx.call(1, "Bern", dep: Fx.at(1)), to: Fx.call(
                                                       2,
                                                       "Thun",
                                                       arr: Fx.at(20)
                                                   ))])]
            r.choice.best = "a"
            r.choice.offers = Array(repeating: .with { $0.id = "a" }, count: 150_000)
        }.serializedData()
        let start = ContinuousClock.now, a = try OutsidePlan.answer(
            [UInt8](j + Data(repeating: 0x1a, count: 1) + [0])[...],
            name: "",
            now: now
        )
        #expect(a.ways.count == 1 && a.best == "a" && start.duration(to: .now) < .seconds(20))
    }

    @Test func theDayIsSaidAsInTheApp() {
        for n in 0 ..< 400 {
            let d = Date(timeIntervalSince1970: now + Double(n) * 86_400)
            #expect(OutsideClock.day(d, locale: AppText.locale) == SwissTime.day(d))
        }
        #expect(OutsideClock.day(Date(timeIntervalSince1970: now), locale: Locale(identifier: "en_CH")) == "Tue 8 Dec")
    }
}
