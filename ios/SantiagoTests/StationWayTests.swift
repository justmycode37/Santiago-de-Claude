// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// A journey's walks through a station with a 3D model: the model's way inside, the engine's street up to it (`routeStationWalk` and
/// `timeWalk` of src/app/routing.ts).
final class StationWayTests: XCTestCase {
    /// The made-up station as Bern: its square is 34 m south of the middle, platform 1 up some stairs.
    nonisolated static func madeUp(_ key: String) throws -> Station3D.Model {
        try StationScriptPayload.decode(Station3D.Model.self, from: Data(Station3DFixture.script.replacingOccurrences(of: "0000001", with: "8507000").utf8))
    }
    private let stations = StationWalks(load: { try StationWayTests.madeUp($0) })
    private let bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
    private func south(_ m: Double) -> CLLocationCoordinate2D { .init(latitude: bern.latitude - m / 111_195, longitude: bern.longitude) }
    private var options: Kante_V1_PlanOptions { .with { $0.walkSpeed = 1.3 } }

    /// Ten minutes on foot to Bern platform 1, from 300 m south, and a train at 12:10.
    private func timeline(platform: String = "1") -> JourneyTimeline {
        JourneyTimeline(Journey(Fx.journey("a", [
            Fx.walk(.access, dep: Fx.at(0), arr: Fx.at(9), metres: 340, geometry: Polyline.encode([south(300), bern]), from: south(300), to: bern),
            Fx.ride("ic", line: Fx.ic, headsign: "Zürich HB", from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: platform, dep: Fx.at(10), pos: bern),
                    to: Fx.call(5, "Nowhere", id: "st:Parentch:1:sloid:99999", arr: Fx.at(60), pos: south(-90_000))),
        ])), destination: "Work")
    }
    private func ask(_ t: JourneyTimeline) throws -> StationAsk {
        try XCTUnwrap(JourneyStations(t).ask(forStep: 0, options: options) { .init(walkKmh: 4.7, day: $0) })
    }
    private actor Street {
        var asked: [Kante_V1_WalkRequest] = []
        func walk(_ r: Kante_V1_WalkRequest, approximate: Bool) -> Kante_V1_Walk {
            asked.append(r)
            return .with { $0.durationS = 200; $0.distanceM = 260; $0.stairsUp = 4; $0.approximate = approximate
                $0.geometry = Polyline.encode([r.from.pos.coordinate, r.to.pos.coordinate])
                $0.steps = [.with { $0.kind = .depart; $0.text = "Walk 260 m"; $0.to = 1 }, .with { $0.kind = .arrive; $0.from = 1; $0.to = 1 }] }
        }
    }
    private func way(_ t: JourneyTimeline, approximate: Bool = false, _ street: Street = Street()) async throws -> StationWay? {
        await StationWay.find(try ask(t), stations: stations) { await street.walk($0, approximate: approximate) }
    }

    func testTheStreetToTheStationAndTheWayInside() async throws {
        let t = timeline(), street = Street(), found = try await way(t, street), way = try XCTUnwrap(found)
        let asked = await street.asked
        XCTAssertEqual(asked.count, 1, "the platform is the model's")
        XCTAssertTrue(asked[0].to.exact)
        XCTAssertFalse(asked[0].to.hasQuay)
        XCTAssertLessThan(OutsideModel.distanceM(asked[0].from.pos.coordinate, south(300)), 0.1)
        XCTAssertNil(way.after)

        let old = try XCTUnwrap(t.steps[0].walks.last), w = way.walk(for: old), parts = try XCTUnwrap(WalkParts(w))
        XCTAssertEqual(Int(w.durationS), 200 + way.inside.seconds)
        XCTAssertEqual([w.arr, w.dep], [old.arr, old.arr - UInt32(w.durationS)], "there in time, so off later or earlier")
        XCTAssertEqual(w.levels.count, parts.coordinates.count)
        XCTAssertEqual(parts.floors.map(\.to), way.inside.floors.map(\.to))
        XCTAssertFalse(parts.floors.isEmpty)
        XCTAssertEqual(parts.directions.map(\.text), ["Walk 260 m"] + way.inside.directions.map(\.text))
        for (a, b) in zip(parts.directions.dropFirst(), way.inside.directions) {
            XCTAssertEqual(a.coordinates.count, b.coordinates.count, b.text)
            if let x = a.coordinates.first, let y = b.coordinates.first { XCTAssertLessThan(OutsideModel.distanceM(x, y), 0.1, b.text) }
        }
        XCTAssertFalse(parts.isUnchecked)
        XCTAssertFalse(w.stepFree)
    }

    func testTheJourneyTakesIt() async throws {
        var t = timeline()
        let found = try await way(t), way = try XCTUnwrap(found), before = OutsideModel.outside(of: t.journey, shelter: .empty)
        t.takeStationWay(way, for: 0, speed: 1.3)
        t.applyLiveTimes(now: Double(Fx.noon))
        let seconds = Double(200 + way.inside.seconds)
        XCTAssertTrue(t.steps[0].isStations)
        XCTAssertEqual(t.steps[0].walkS, seconds)
        XCTAssertEqual(t.steps[0].t1, Double(Fx.at(9)))
        XCTAssertEqual(t.start, Double(Fx.at(9)) - seconds, "the list says when to leave by it")
        XCTAssertEqual(JourneyTimeline(t.journey, destination: "Work").steps[0].walkS, seconds, "so does the trip that is followed, and one opened again")
        XCTAssertGreaterThan(Polyline.decode(try XCTUnwrap(t.journey.parts[0].walk).geometry).count, 3, "the map draws it")
        XCTAssertEqual(OutsideModel.outside(of: t.journey, shelter: .empty).minutes, before.minutes, "the time outside is the plan's")
        XCTAssertNil(try XCTUnwrap(JourneyStations(t).ask(forStep: 0, options: options) { .init(day: $0) }).whole.limitS.nonZero)
    }

    /// With no answer for the street the engine's own walk is the better one; a street without a way is a guess, the station is not.
    func testTheStreet() async throws {
        let t = timeline(), none = await StationWay.find(try ask(t), stations: stations) { _ in throw KanteError(reason: .down) }
        XCTAssertNil(none)
        let found = try await way(t, approximate: true), parts = try XCTUnwrap(WalkParts(try XCTUnwrap(found).walk(for: t.steps[0].walks[0])))
        XCTAssertEqual(parts.approxTo, 1)
        XCTAssertFalse(parts.approximate)
        XCTAssertFalse(parts.floors.isEmpty)
    }

    /// The timetable can have two platforms at one spot: they are two questions. One the model does not have is where the timetable has it.
    func testAnotherPlatformIsAnotherWay() async throws {
        let one = timeline(), three = timeline(platform: "3")
        XCTAssertNotEqual(try ask(one), try ask(three))
        let a = try await way(one), b = try await way(three)
        XCTAssertGreaterThan(OutsideModel.distanceM(try XCTUnwrap(a?.inside.coordinates.last), try XCTUnwrap(b?.inside.coordinates.last)), 10)
        let found = try await way(timeline(platform: "9")), nine = try XCTUnwrap(found)
        XCTAssertFalse(nine.inside.endsAtPlatform)
        let end = try XCTUnwrap(Polyline.decode(nine.walk(for: one.steps[0].walks[0]).geometry).last)
        XCTAssertLessThan(OutsideModel.distanceM(end, bern), 3)
    }

    /// The way inside, made up: 30 m and 40 s, up an escalator and then a lift.
    private func inside(length: Int = 30, seconds: Int = 40) -> StationWalk {
        let a = south(30), b = south(10)
        return StationWalk(coordinates: [a, b, bern], levels: [0, 1, 2], length: length, seconds: seconds,
                           directions: [.init(kind: .stairsUp, text: "Up", coordinates: [a, b], connector: "escalator", from: 0, to: 1),
                                        .init(kind: .stairsUp, text: "Lift", coordinates: [b, bern], connector: "lift", from: 1, to: 2)],
                           floors: [], startsAtPlatform: false, endsAtPlatform: false, notice: nil)
    }
    /// A street of two points whose every number is `n`.
    private func street(_ n: UInt32) -> Kante_V1_Walk {
        .with {
            $0.durationS = Int32(clamping: n)
            ($0.distanceM, $0.climbM, $0.descentM) = (n, n, n)
            ($0.stairsUp, $0.stairsDown, $0.escalators, $0.lifts) = (n, n, n, n)
            $0.geometry = Polyline.encode([south(300), south(30)])
            $0.steps = [.with { $0.kind = .walk; $0.from = n; $0.to = n }]
            $0.covered = [.with { $0.from = n; $0.to = n }]
            $0.approxEnd = n
        }
    }

    func testTheNumbersOfAWalkAddUp() {
        let old = Kante_V1_Walk.with { $0.kind = .egress; $0.dep = Fx.noon }
        let w = StationWay(before: street(1), inside: inside(), after: street(1)).walk(for: old)
        XCTAssertEqual([w.distanceM, w.climbM, w.descentM], [32, 2, 2])
        XCTAssertEqual([w.stairsUp, w.stairsDown, w.escalators, w.lifts], [2, 2, 3, 3])
        XCTAssertEqual(w.durationS, 42)
        XCTAssertEqual([w.dep, w.arr], [Fx.noon, Fx.noon + 42])
        // (two points of the street before, three inside)
        XCTAssertEqual(w.steps.map(\.from), [1, 2, 3, 6])
        XCTAssertEqual(w.steps.map(\.to), [1, 3, 4, 6])
        XCTAssertEqual(w.covered.map(\.to), [1, 6])
        XCTAssertEqual(w.approxEnd, 6)
    }

    /// What is more than a walk can say is the most it can.
    func testAWalkOfAnyNumbersIsStillAWalk() {
        let most = UInt32.max, old = Kante_V1_Walk.with { $0.kind = .egress; $0.dep = most - 5 }
        let w = StationWay(before: street(most), inside: inside(length: .max, seconds: .max), after: street(most)).walk(for: old)
        XCTAssertEqual([w.distanceM, w.climbM, w.descentM], [most, most, most])
        XCTAssertEqual([w.stairsUp, w.stairsDown, w.escalators, w.lifts], [most, most, most, most])
        XCTAssertEqual(w.durationS, Int32.max)
        XCTAssertEqual([w.dep, w.arr], [most - 5, most])
        XCTAssertEqual(w.steps.map(\.to), [most, 3, 4, most])
        XCTAssertEqual(w.covered.map(\.from), [most, most])
        XCTAssertEqual(w.approxEnd, most)
        XCTAssertNotNil(WalkParts(w))
    }

    /// In another language the directions are asked for again.
    func testItsWordsBelongToTheQuestion() throws {
        let now = try ask(timeline())
        var other = now
        other.words = "/fr.lproj"
        XCTAssertEqual(now, try ask(timeline()))
        XCTAssertNotEqual(now, other)
    }

    func testAStationWithoutAModel() async throws {
        let t = timeline(), off = StationWalks(load: { _ in throw KanteError(reason: .down) })
        let none = await StationWay.find(try ask(t), stations: off) { _ in .init() }
        XCTAssertNil(none)
        XCTAssertNil(JourneyStations(t).ask(forStep: 1, options: options) { .init(day: $0) }, "a ride")
    }
}

private extension Float { var nonZero: Float? { self == 0 ? nil : self } }
