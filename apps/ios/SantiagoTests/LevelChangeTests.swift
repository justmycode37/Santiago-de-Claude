// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// The change from platform 11 to 41/42 at Zürich HB, from the journey the engine plans to the level the map shows on the way (docs/world-levels.md, "Which level is shown").
struct LevelChangeTests {
    init() throws {
        try RulesDoor.open()
    }

    private static let eleven = CLLocationCoordinate2D(latitude: 47.378913, longitude: 8.536575),
                       below = CLLocationCoordinate2D(
                           latitude: 47.378823,
                           longitude: 8.53876
                       )
    private static let prefs: (String?) -> StationRouter.Prefs = { .init(walkKmh: 4.7, day: $0) }

    private static let legs: [Kante_V1_Leg] = {
        let id = "st:Parentch:1:sloid:3000", bern = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
        return [
            Fx.ride(
                "ic",
                line: Fx.ic,
                headsign: "Zürich HB",
                from: Fx.call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "7", dep: Fx.at(0), pos: bern),
                to: Fx.call(5, "Zürich HB", id: id, label: "11", arr: Fx.at(56), pos: eleven)
            ),
            Fx.walk(
                .transfer,
                dep: Fx.at(56),
                arr: Fx.at(61),
                metres: 330,
                geometry: Polyline.encode([eleven, below]),
                from: eleven,
                to: below
            ),
            Fx.ride(
                "s",
                line: Fx.ic,
                headsign: "Winterthur",
                from: Fx.call(1, "Zürich HB", id: id, label: "41/42", dep: Fx.at(66), pos: below),
                to: Fx.call(
                    5,
                    "Winterthur",
                    id: "st:Parentch:1:sloid:6000",
                    label: "6",
                    arr: Fx.at(90),
                    pos: .init(latitude: 47.5003, longitude: 8.7238)
                )
            ),
        ]
    }()
    /// The trip as it is followed, with the station's own way that came only after the start: what it was planned as, and which step the change is.
    private func followed() async throws -> (m: Traveller, planned: JourneyTimeline, i: Int) {
        var m = Traveller(Self.legs, to: "Winterthur")
        let planned = m.f.trip, i = try #require(planned.steps.firstIndex { $0.kind == .change }),
            model = try StationFiles.model("zurich").0
        let ask = try #require(m.f.stationAsk(i, prefs: Self.prefs))
        let way = try #require(await StationWay.find(ask, stations: StationWalks(load: { _ in model })) { _ in
            throw KanteError(reason: .down)
        })
        #expect(m.f.took([(i, ask, way)], prefs: Self.prefs, watch: &m.watch, now: m.now) == [i])
        return (m, planned, i)
    }
    /// Goes along the change, a fix every so many metres, `side` metres beside it below ground.
    private func walk(
        _ m: inout Traveller,
        _ i: Int,
        every step: Double,
        acc: Double,
        underAcc: Double,
        side: Double,
        _ each: (Traveller, Double) throws -> Void
    ) throws {
        let line = m.f.layout.steps[i].line, p = try #require(m.f.trip.steps[i].parts),
            cum = LiveGeo.cumKm(p.coordinates), t0 = Double(Fx.at(56))
        for s in stride(from: 0.0, through: line.lengthKm * 1000, by: step) {
            var c = try #require(line.point(atShare: s / 1000 / line.lengthKm))
            let isUnder = (p.levels[LiveGeo.segAt(cum, s / 1000)] ?? 0) < -0.5
            if isUnder { c.latitude += side / 111_195 }
            m.fix(c, t0 + s / 1.3, acc: isUnder ? underAcc : acc)
            try each(m, s)
        }
    }
    /// The map's engine hears of the walk with its levels, down from the street, and how far along it they are.
    @Test func theMapHearsHowFarDownTheyAre() async throws {
        var (m, _, i) = try await followed()
        var step = try #require(LevelStep(i, of: m.f.trip, isFollowed: true)), last = 0.0
        let line = try #require(step.walk.first), levels = line.levels.compactMap(\.self)
        #expect(line.line.count == line.levels.count && levels.first == 0 && levels.last == -3 && step.ride == nil)
        try walk(&m, i, every: 20, acc: 8, underAcc: 8, side: 0) { m, _ in
            guard let at = m.f.track?.snap.place, at.i == i else { return }
            step.metres = at.kmIn * 1000
            #expect(step.metres >= last)
            last = step.metres
        }
        let start = try #require(step.start(on: -4))
        #expect(last > 200 && start.key == "walk \(i)" && start.level == -4 && !start.isWaiting)
        #expect(LiveGeo.distM(start.place, Self.below) < 40)
        // then they wait at 41/42, until they are on board
        let wait = try #require(LevelStep(i + 1, of: m.f.trip, isFollowed: true))
        #expect(wait.ride?.platform == "41/42" && wait.ride?.mode == .train && wait.walk.first?.levels == line.levels)
        #expect(wait.start(on: -4)?.isWaiting == true)
        #expect(LevelStep(i + 1, of: m.f.trip, isFollowed: true, isAboard: true) == nil)
        #expect(LevelStep(i + 1, of: m.f.trip, isFollowed: false) == nil, "a platform that is only looked at")
    }

    /// Below ground GPS is tens of metres off: the engine is not asked for a walk from there, which would be one on the street.
    @Test func aCoarseFixBelowGroundTakesNobodyToTheStreet() async throws {
        var (m, _, i) = try await followed()
        let was = m.f.trip.steps[i].parts?.levels
        try walk(&m, i, every: 2, acc: 8, underAcc: 32, side: 55) { _, _ in }
        #expect(m.asked.isEmpty && m.f.trip.steps[i].reroute == nil && m.f.trip.steps[i].parts?.levels == was)
        // (one that is as good as on the street: they have come up somewhere else)
        (m, _, i) = try await followed()
        m.answer = { _ in .refused }
        try walk(&m, i, every: 2, acc: 8, underAcc: 8, side: 55) { _, _ in }
        #expect(!m.asked.isEmpty)
    }

    /// Where the engine is told that a walk changes its level.
    private static func steps(_ legs: [TransitLeg]) throws -> [Kante_V1_WalkStep] {
        try legs.compactMap(\.walk).flatMap { try Kante_V1_Walk(serializedBytes: $0).steps }
            .filter { $0.level != $0.toLevel }
    }

    /// The way that came after the start has its levels and stairs on the map, as one that was there before.
    @Test func aWayThatCameLateHasItsLevelsOnTheMap() async throws {
        let (m, planned, i) = try await followed(), part = try #require(m.f.trip.part(ofStep: i))
        let moved = m.f.mapWays(planned: planned), late = JourneyMapParts(planned.journey, rerouted: moved),
            early = JourneyMapParts(m.f.trip.journey)
        #expect(Array(moved.keys) == [part] && moved[part]?.walk != nil && moved[part]?.behind == 0)
        let a = late.lines.filter { $0.step == part }, b = early.lines.filter { $0.step == part }
        #expect(!a.isEmpty && a.map(\.kind) == b.map(\.kind))
        let told = try [late, early].map { try Self.steps($0.legs.filter { $0.step == part }) }
        #expect(told[0] == told[1] && told[0].contains { $0.toLevel < $0.level })
    }

    /// A walk from where they left the way: that way stays behind them, and what is ahead has its stairs where they are.
    @Test func aWalkFromWhereTheyAreHasItsStairsAfterWhatIsBehind() throws {
        let c = [(8.5360, 47.3780), (8.5364, 47.3780), (8.5364, 47.3784), (8.5370, 47.3784), (8.5376, 47.3784)]
            .map { CLLocationCoordinate2D(
                latitude: $0.1,
                longitude: $0.0
            ) }
        var w = Fx.walk(
            .transfer,
            dep: Fx.at(56),
            arr: Fx.at(61),
            metres: 90,
            geometry: Polyline.encode(Array(c[2...])),
            from: c[2],
            to: c[4]
        ).walk
        w.levels = [0, 0, -1].map { l in .with { $0.level = l } }
        w.steps = [.with { ($0.kind, $0.from, $0.to, $0.level, $0.toLevel) = (.stairsDown, 1, 2, 0, -1) }]
        let j = Journey(Fx.journey("a", Self.legs)), part = try #require(j.parts.firstIndex { $0.walk != nil })
        let parts = JourneyMapParts(j, rerouted: [part: .init(line: c, behind: 2, walk: w)]), km = LiveGeo.cumKm(c)
        let legs = parts.legs.filter { $0.step == part }
        #expect(legs.map(\.path.count) == [3, 3] && legs.map(\.isOwnWay) == [true, true] && legs[0].walk == nil)
        #expect(try Self.steps(legs).map(\.from) == [1] && legs.last?.path[1] == c[3].pair)
        let own = parts.lines.filter { $0.step == part }
        #expect(own.count == 2 && own[0].coordinates.count == 3 && legs[0].levels == [])
        #expect(abs(own[1].from - km[2]) < 1e-9 && own.map { parts.legs[$0.leg] } == legs)
    }

    /// Ten minutes at platform 41 with a fix that is off by a hundred metres: nobody takes them up to the street.
    @Test(arguments: [65.0, 120]) func whoWaitsBelowGroundStaysThere(_ accuracy: Double) async throws {
        let model = try StationFiles.model("zurich").0, session = IndoorSession(model, options: .init(seed: 7)),
            p = Self.below
        await session.start(level: -4, at: model.toLocal(p), key: "wait 4")
        var said: Set<Double> = []
        for t in 0 ..< 300 {
            await session.pressure(960 + 0.05 * sin(Double(t) / 9), t: Double(t) * 2)
            if t % 5 == 0 { await session.gps(
                latitude: p.latitude + 60 / 111_195 * sin(Double(t)),
                longitude: p.longitude,
                accuracy: accuracy,
                course: nil,
                at: Double(t) * 2,
                now: Double(t) * 2
            ) }
            if let l = await session.level(now: Double(t) * 2, over: 0.75) { said.insert(l) }
        }
        #expect(said == [-4])
    }

    /// With GPS alone everybody is on the street, surely: the sensors have a level only once the air pressure has said something, and it is the walk's where that began.
    @Test func theSensorsSayALevelOnlyByTheAirPressure() async throws {
        let model = try StationFiles.model("zurich").0, session = IndoorSession(model, options: .init(seed: 7)),
            p = Self.below
        for t in 0 ..< 20 { await session.gps(
            latitude: p.latitude,
            longitude: p.longitude,
            accuracy: 6,
            course: nil,
            at: Double(t),
            now: Double(t)
        ) }
        #expect(await session.estimate.map { $0.level > -4 } == true)
        #expect(await session.level(now: 20, over: 0.75) == nil)
        await session.start(level: -4, at: model.toLocal(p), key: "walk 1")
        #expect(await session.level(now: 20, over: 0.75) == nil)
        for t in 21 ..< 40 { await session.pressure(960, t: Double(t)) }
        #expect(await session.level(now: 40, over: 0.75) == -4)
        // the pressure alone, with GPS: how far up or down from where, nobody has said
        let blind = IndoorSession(model, options: .init(seed: 7))
        for t in 0 ..< 40 { await blind.gps(
            latitude: p.latitude,
            longitude: p.longitude,
            accuracy: 6,
            course: nil,
            at: Double(t),
            now: Double(t)
        ); await blind.pressure(960, t: Double(t)) }
        #expect(await blind.level(now: 40, over: 0.75) == nil)
        await blind.start(level: -4, at: model.toLocal(p), key: "walk 1")
        for t in 41 ..< 60 { await blind.pressure(960, t: Double(t)) }
        #expect(await blind.level(now: 60, over: 0.75) == -4)
        // (the same walk again changes nothing)
        await session.start(level: 0, at: model.toLocal(p), key: "walk 1")
        #expect(await session.level(now: 41, over: 0.75) == -4)
    }
}
