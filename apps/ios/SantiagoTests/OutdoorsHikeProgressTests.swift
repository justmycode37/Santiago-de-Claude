// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// Where you are along a hike, against the web's cases (apps/web/tests/test_extensions.mts).
final class OutdoorsHikeProgressTests: XCTestCase {
    private typealias Leg = (from: Double, to: Double, gapS: Double)
    private struct Walked { var walk: HikeWalk, seen: [HikeProgress?]; var last: HikeProgress? { seen.last ?? nil } }

    private static let origin = CLLocationCoordinate2D(latitude: 47, longitude: 8)
    /// Trails in kilometres east and north of 47, 8, a point every 20 m.
    private static func line(_ xy: (Double, Double)...) -> HikeLine {
        let corners = xy.map { LiveGeo.offset(origin, east: $0.0 * 1000, north: $0.1 * 1000) },
            at = LiveGeo.cumKm(corners), end = at.last!, n = Int((end / 0.02).rounded())
        return HikeLine(points: (0 ... n).map { LiveGeo.pointAt(corners, at, km: end * Double($0) / Double(n)) })
    }
    private let loop = line((0, 0), (2, 0), (2, 2), (0, 2), (0, 0)) // 8 km
    private let back = line((0, 0), (4, 0), (0, 0)) // 4 km there, 4 km back
    private let zigzag = line(
        (-0.5, 0),
        (0.15, 0),
        (0.15, 0.015),
        (0, 0.015),
        (0, 0.03),
        (0.15, 0.03),
        (0.15, 0.045),
        (0, 0.045),
        (0, 0.06),
        (0.5, 0.06)
    ) // legs 150 m long, 15 m apart
    private let hairpin = line((0, 0), (1, 0), (1, 0.03), (0, 0.03), (0, 0.06), (1, 0.06)) // 3 legs 30 m apart

    private func place(_ line: HikeLine, _ km: Double, east: Double = 0, north: Double = 0) -> CLLocationCoordinate2D {
        LiveGeo.offset(LiveGeo.pointAt(line.points, line.cum, km: km), east: east, north: north)
    }
    private func follow(
        _ line: HikeLine,
        _ walk: HikeWalk?,
        _ at: CLLocationCoordinate2D,
        _ time: Double,
        accuracy: Double = 10
    ) -> HikeWalk? {
        HikeWalk.follow(line, walk, LiveFix(coordinate: at, accuracy: accuracy, time: time))
    }

    /// Walks the legs one after the other at 4 km/h, a fix every 10 s and a few metres off; `gapS`: how long the phone was away before.
    private func walk(_ line: HikeLine, _ legs: [Leg], after: HikeWalk? = nil) -> Walked {
        var t = after?.seen ?? 1e12, i = 0.0, walk = after, seen: [HikeProgress?] = []
        for leg in legs {
            t += (leg.gapS - 10) * 1000
            let n = max(1, Int((abs(leg.to - leg.from) / (4.0 / 360)).rounded()))
            for k in 0 ... n {
                i += 1
                t += 10_000
                walk = follow(
                    line,
                    walk,
                    place(
                        line,
                        leg.from + (leg.to - leg.from) * Double(k) / Double(n),
                        east: 6 * sin(i),
                        north: 6 * cos(i * 1.7)
                    ),
                    t
                )
                seen.append(walk?.progress(on: line))
            }
        }
        return Walked(walk: walk!, seen: seen)
    }
    private func says(_ p: HikeProgress?) -> String {
        p
            .map {
                String(format: "%.1f left, ", $0.left) + ($0.isToEnd ? "to the end" : "to the start") +
                    ($0.hasArrived ? ", there" : "")
            } ?? "unsure"
    }
    private func run(_ line: HikeLine, _ legs: (Double, Double)...) -> String {
        says(walk(
            line,
            legs.map { ($0.0, $0.1, 10) }
        ).last)
    }
    /// Walked `a`, then `b` after a time in the pocket.
    private func later(_ line: HikeLine, _ a: (Double, Double), _ b: (Double, Double),
                       _ gapS: Double) -> String
    {
        says(walk(
            line,
            [(a.0, a.1, 10), (b.0, b.1, gapS)]
        ).last)
    }

    func testALoopAndThereAndBack() {
        XCTAssertEqual(
            [
                run(loop, (0, 0)),
                run(loop, (0, 3)),
                run(loop, (0, 8)),
                run(loop, (8, 7)),
                run(loop, (5, 6)),
                run(loop, (6, 5))
            ],
            [
                "8.0 left, to the end",
                "5.0 left, to the end",
                "0.0 left, to the end, there",
                "7.0 left, to the start",
                "2.0 left, to the end",
                "5.0 left, to the start"
            ]
        )
        XCTAssertEqual(
            [
                run(back, (0, 0)),
                run(back, (0, 3)),
                run(back, (0, 5)),
                run(back, (0, 8)),
                run(back, (2, 2)),
                run(back, (2, 2.2)),
                run(back, (6, 6.2))
            ],
            [
                "8.0 left, to the end",
                "5.0 left, to the end",
                "3.0 left, to the end",
                "0.0 left, to the end, there",
                "unsure",
                "5.8 left, to the end",
                "1.8 left, to the end"
            ]
        )
    }

    func testBackFromTheFarEnd() throws {
        let seen = walk(loop, [(4, 8, 10), (8, 8, 10), (8, 7.8, 10)]).seen,
            there = try XCTUnwrap(seen.firstIndex { $0?.hasArrived == true })
        XCTAssertTrue(seen[there...].allSatisfy { p in
            p.map { $0.hasArrived || !$0.isToEnd || $0.left < 0.15 } ?? true
        })
        XCTAssertEqual(says(seen.last!), "7.8 left, to the start")
    }

    /// Halfway, both ways have the same way left, but not the same climb.
    func testHalfwayIsNotSaidBeforeYouMove() {
        XCTAssertEqual(
            [run(loop, (4, 4)), run(loop, (4, 4.2)), run(loop, (4, 3.8))],
            ["unsure", "3.8 left, to the end", "3.8 left, to the start"]
        )
    }

    func testTurnedRoundAndBetweenHairpins() {
        XCTAssertEqual(
            [run(back, (0, 3), (3, 2)), run(hairpin, (0, 1.56)), run(hairpin, (0, 2.56))],
            ["2.0 left, to the start", "1.5 left, to the end", "0.5 left, to the end"]
        )
    }

    func testNeverAWrongNumberOnTheWay() {
        for (name, line, to) in [
            ("loop", loop, 8.0),
            ("back", back, 8),
            ("hairpin", hairpin, 3.06),
            ("zigzag", zigzag, 1.66)
        ] {
            let seen = walk(line, [(0, to, 10)]).seen
            let wrong = seen.enumerated()
                .filter { k, p in
                    p.map { abs(line.km - to * Double(k) / Double(seen.count - 1) - $0.left) > 0.12 } ?? false
                }.count
            XCTAssertEqual(wrong, 0, name)
            XCTAssertGreaterThan(Double(seen.compactMap(\.self).count), Double(seen.count) * 0.9, name)
        }
    }

    func testOutOfThePocket() {
        // away for 45 min: 3 km on, past the far end; or for 5 min only: 300 m on, still before it
        XCTAssertEqual(
            [
                later(back, (0, 1), (4, 4), 2700),
                later(back, (0, 2.8), (5.8, 5.8), 2700),
                later(back, (0, 3.4), (3.7, 3.7), 270)
            ],
            ["4.0 left, to the end", "2.2 left, to the end", "4.3 left, to the end"]
        )
        // ten minutes later at a place passed both ways: 100 m on after a rest, or already on the way back?
        XCTAssertEqual(
            [
                later(back, (0, 3.5), (3.6, 3.6), 600),
                later(back, (0, 3.5), (3.6, 3.8), 600),
                later(back, (0, 3.5), (4.4, 4.6), 600)
            ],
            ["unsure", "4.2 left, to the end", "3.4 left, to the end"]
        )
        // opened at a loop's start, then in the pocket: walked the other way, or fast the signed way?
        XCTAssertEqual(
            [
                later(loop, (0, 0), (5, 5), 3600),
                later(loop, (0, 0), (5, 4.8), 3600),
                later(loop, (0, 0), (3, 3.2), 3600)
            ],
            ["unsure", "4.8 left, to the start", "4.8 left, to the end"]
        )
        // also where the loop ends 20 m from its start, or is a small one at the far end
        let open = Self.line((0, 0), (2, 0), (2, 2), (0, 2), (0, 0.02)), summit = Self.line(
            (0, 0),
            (4, 0),
            (4.3, 0.3),
            (4.6, 0),
            (4.3, -0.3),
            (4, 0),
            (0, 0)
        )
        XCTAssertEqual([later(open, (0, 0), (5, 5), 3600), later(summit, (0, 0), (5, 5), 3600)], ["unsure", "unsure"])
    }

    /// The ends of a loop 70 m apart: going on from one to the other is not setting off again.
    func testALoopThatIsNotClosed() throws {
        let wide = Self.line((0, 0), (2, 0), (2, 2), (0, 2), (0, 0.07))
        XCTAssertEqual(
            [later(wide, (0, 0), (5, 5), 3600), later(wide, (0, 0), (5, 4.8), 3600)],
            ["unsure", "4.8 left, to the start"]
        )
        for (from, to, y) in [(wide.km - 1, wide.km, (70.0, 0.0)), (1, 0, (0, 70))] {
            var w = walk(wide, [(from, to, 10)]).walk
            for i in 0 ... 12 { w = try XCTUnwrap(follow(
                wide,
                w,
                LiveGeo.offset(Self.origin, east: 0, north: y.0 + (y.1 - y.0) * min(1, Double(i) / 7)),
                w.seen + 10_000
            )) }
            XCTAssertEqual(w.progress(on: wide)?.hasArrived, true, says(w.progress(on: wide)))
        }
    }

    func testARest() throws {
        func still(_ w: HikeWalk, _ s: Double) throws -> HikeWalk {
            try XCTUnwrap(follow(
                back,
                w,
                w.at.place,
                w.time + s * 1000
            ))
        }
        // an hour later at the very place it was last seen at, on the way back by now? But a rest seen all along is no time to have walked in
        let up = walk(back, [(0, 3.5, 10)]).walk, rested = try (0 ..< 60).reduce(up) { w, _ in try still(w, 10) }
        XCTAssertEqual(
            [says(try still(up, 3600).progress(on: back)), says(rested.progress(on: back))],
            ["unsure", "4.5 left, to the end"]
        )
        XCTAssertTrue(walk(back, [(3.5, 3.7, 10)], after: rested).seen.allSatisfy { ($0?.left ?? 0) > 4.2 })
        // an hour on a bench by the trail changes nothing
        let bench = walk(loop, [(0, 3, 10)] + Array(repeating: (3, 3, 10), count: 180)).seen
        XCTAssertTrue(bench.suffix(300).allSatisfy { p in p.map { abs($0.left - 5) < 0.05 && $0.isToEnd } ?? false })
    }

    func testOffTheTrail() throws {
        let on = walk(loop, [(0, 3, 10)]).walk
        let hut = try XCTUnwrap(follow(loop, on, place(loop, 3, east: 200), on.time + 300_000))
        XCTAssertEqual(try XCTUnwrap(hut.off), 200, accuracy: 15)
        XCTAssertEqual(says(hut.progress(on: loop)), "5.0 left, to the end")
        let again = walk(loop, [(3.1, 3.2, 1800)], after: hut)
        XCTAssertEqual(says(again.last), "4.8 left, to the end")
        XCTAssertNil(again.walk.off)
        // out of the pocket beside the trail: not where it was last seen
        let seenOff = try XCTUnwrap(follow(loop, on, place(loop, 3, east: 200), on.time + 30_000)),
            later = try XCTUnwrap(follow(
                loop,
                seenOff,
                place(loop, 3.2, east: 200),
                on.time + 900_000
            ))
        XCTAssertEqual([hut, seenOff, later].map { $0.unseen > 0 }, [true, false, true])
        // a quarter of an hour beside the trail, seen all along, then back on it 90 m earlier: not on the way back
        let up = walk(back, [(0, 3.5, 10)]).walk
        let beside = try (0 ..< 90).reduce(up) { w, _ in try XCTUnwrap(follow(
            back,
            w,
            LiveGeo.offset(up.at.place, east: 0, north: 70),
            w.seen + 10_000
        )) }
        let onAgain = walk(back, [(3.41, 3.6, 10)], after: beside)
        XCTAssertGreaterThan(try XCTUnwrap(beside.off), 60)
        XCTAssertNil(onAgain.walk.off)
        XCTAssertEqual(says(onAgain.last), "4.4 left, to the end")
        XCTAssertTrue(onAgain.seen.allSatisfy { $0.map { $0.left > 4.2 } ?? true })
        // too coarse to use, or never on the trail: nothing
        XCTAssertEqual(follow(loop, on, place(loop, 5), on.time + 10_000, accuracy: 200)?.seen, on.seen)
        XCTAssertNil(follow(loop, nil, place(loop, 3, east: 900), 1, accuracy: 5))
    }

    func testTheHeightsAhead() {
        let profile = HikeProfile(samples: zip([0.0, 1, 3, 4], [500.0, 700, 600, 900]).map { HikeProfile.Sample(
            km: $0,
            height: $1,
            at: Out.p(8, 47)
        ) })
        func ahead(_ km: Double,
                   _ isToEnd: Bool) -> [Double]
        {
            profile.ahead(km: km, isToEnd: isToEnd).samples.map(\.height)
        }
        XCTAssertEqual([ahead(0, true), ahead(2, true), ahead(2, false), ahead(4, true), ahead(4, false)],
                       [[500, 700, 600, 900], [650, 600, 900], [650, 700, 500], [900], [900, 600, 700, 500]])
        let c = profile.ahead(km: 2, isToEnd: true).climb
        XCTAssertEqual([c.up, c.down], [300, 50])
        XCTAssertEqual(profile.sample(at: 2)?.height, 650)
    }

    // MARK: A file in parts (the web does not know where its gaps are)

    /// 1 km to the east, 2 km that nobody walked, 1 km on; 100 m up in each part and 500 m in the gap.
    private var parts: Hike {
        func part(_ from: Double, _ low: Double) -> [HikePoint] {
            (0 ... 50).map { i in
                let c = LiveGeo.offset(Self.origin, east: from + Double(i) * 20, north: 0)
                return HikePoint(c.longitude, c.latitude, low + Double(i) * 2)
            }
        }
        return Hike(
            id: "g:parts",
            name: "Parts",
            stretch: "",
            points: part(0, 500) + part(3000, 1100),
            gapKm: 2,
            starts: [51]
        )
    }

    func testAGapIsNotWalked() throws {
        let hike = parts, line = try XCTUnwrap(HikeLine(hike)), profile = try XCTUnwrap(HikeProfile.own(hike))
        XCTAssertEqual(line.km, 2, accuracy: 0.01)
        let half = walk(line, [(0, 0.5, 10)])
        XCTAssertEqual(says(half.last), "1.5 left, to the end")
        // by bus to the second part, and on
        let on = try (0 ... 30).reduce(half.walk) { w, i in
            try XCTUnwrap(follow(
                line,
                w,
                LiveGeo.offset(Self.origin, east: 3000 + Double(i) * 11, north: 4),
                w.seen + (i == 0 ? 1_800_000 : 10_000)
            ))
        }
        XCTAssertEqual(says(on.progress(on: line)), "0.7 left, to the end")
        // (also exactly where one part ends and the next begins: the 500 m between them are not climbed)
        let second = profile.samples[try XCTUnwrap(profile.starts.first)].km
        for (km, isToEnd, up, down) in [
            (0.5, true, 150, 0),
            (1.5, true, 50, 0),
            (0.5, false, 0, 50),
            (1.5, false, 0, 150),
            (second, true, 100, 0),
            (line.cum[50], true, 100, 0),
            (second, false, 0, 100)
        ] {
            let c = profile.ahead(km: km, isToEnd: isToEnd).climb
            XCTAssertEqual(Double(c.up), Double(up), accuracy: 3, "\(km)")
            XCTAssertEqual(Double(c.down), Double(down), accuracy: 3, "\(km)")
        }
        // in the gap: from the nearer of its sides
        XCTAssertEqual(
            line.metres(LiveGeo.offset(Self.origin, east: 2900, north: 0), from: line.cum[50]),
            100,
            accuracy: 1
        )
    }

    func testAFileOfBeforeWhoseGapsAreNotKnown() {
        var hike = parts
        hike.starts = []
        XCTAssertNil(HikeLine(hike), "half of it is a gap somewhere")
        hike.gapKm = 0.1
        XCTAssertNotNil(HikeLine(hike))
    }

    // MARK: What the page says

    private let noon = SwissTime.moment(date: "2026-07-04", time: "12:00")!
    private func now(
        _ hike: Hike,
        _ line: HikeLine,
        _ km: Double,
        back: Bool = false,
        profile: HikeProfile?,
        kmh: Double = 4.7,
        at: Date? = nil,
        later: Double = 0
    ) -> HikeNow? {
        let at = at ?? noon
        var walk: HikeWalk?
        // (the last fix comes at that moment)
        for i in 0 ... 40 {
            let away = Double(40 - i) * 0.01 * (back ? 1 : -1)
            walk = follow(line, walk, place(line, km + away), at.timeIntervalSince1970 * 1000 - Double(40 - i) * 10_000)
        }
        return HikeNow.of(line, walk!, profile: profile, walkKmh: kmh, now: at.addingTimeInterval(later))
    }

    func testWhatThePageSays() throws {
        let hike = parts, line = try XCTUnwrap(HikeLine(hike)), profile = HikeProfile.own(hike)
        guard case .underway(let a) = now(hike, line, 0.6, profile: profile) else { return XCTFail() }
        XCTAssertEqual(a.km, 1.4, accuracy: 0.02)
        XCTAssertEqual(a.gone, 0.6, accuracy: 0.02)
        XCTAssertEqual(Double(try XCTUnwrap(a.up)), 140, accuracy: 4)
        XCTAssertTrue(a.isToEnd && !a.isOff)
        // 28 min of climbing and half of 21 min of way: 38.5, there at 12:40
        XCTAssertEqual(Double(try XCTUnwrap(a.minutes)), 39, accuracy: 1)
        XCTAssertEqual(a.arrival.map(SwissTime.clock), "12:40")
        XCTAssertEqual(HikeNow.normalKmh, Settings().walkKmh)
        // half as fast, and back to the start, where it goes down
        guard case .underway(let slow) = now(hike, line, 0.6, profile: profile, kmh: 2.35),
              case .underway(let home) = now(
                  hike,
                  line,
                  0.6,
                  back: true,
                  profile: profile
              ) else { return XCTFail() }
        XCTAssertEqual(Double(try XCTUnwrap(slow.minutes)), 77, accuracy: 2)
        XCTAssertFalse(home.isToEnd)
        XCTAssertEqual(home.km, 0.6, accuracy: 0.02)
        XCTAssertEqual(home.gone, 1.4, accuracy: 0.02)
        XCTAssertEqual(home.up, 0)
        // another day, and without heights: no time
        guard case .underway(let late) = now(
            hike,
            line,
            0.6,
            profile: profile,
            at: SwissTime.moment(date: "2026-07-04", time: "23:40")
        ), case .underway(let flat) = now(hike, line, 0.6, profile: nil) else { return XCTFail() }
        XCTAssertNil(late.arrival)
        XCTAssertNotNil(late.minutes)
        XCTAssertTrue(flat.up == nil && flat.minutes == nil && flat.arrival == nil)
        XCTAssertEqual(now(hike, line, 0.6, profile: profile, later: 91), .waiting)
        guard case .arrived(true, let end) = now(hike, line, 2, profile: profile) else { return XCTFail() }
        XCTAssertEqual(end, 2, accuracy: 0.05)
    }

    func testWhatThePageSaysOffTheTrail() throws {
        let hike = parts, line = try XCTUnwrap(HikeLine(hike)), on = walk(line, [(0, 0.6, 10)]).walk
        func says(_ north: Double, _ s: Double, _ w: HikeWalk) throws -> (HikeNow?, HikeWalk) {
            let next = try XCTUnwrap(follow(line, w, place(line, 0.6, north: north), w.seen + s * 1000))
            return (
                HikeNow.of(line, next, profile: nil, walkKmh: 4.7, now: Date(timeIntervalSince1970: next.seen / 1000)),
                next
            )
        }
        let (first, a) = try says(100, 10, on), (second, b) = try says(100, 15, a), (far, c) = try says(400, 60, b), (
            gone,
            _
        ) = try says(1100, 60, c)
        guard case .underway(let one) = first, case .underway(let two) = second else { return XCTFail() }
        XCTAssertEqual([one.isOff, two.isOff], [false, true])
        XCTAssertEqual(far, .off)
        XCTAssertNil(gone)
        XCTAssertEqual(try says(100, 600, on).0, .off, "out of the pocket beside the trail")
    }

    // MARK: The store

    func testTheStoreFollows() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hike = parts, line = try XCTUnwrap(HikeLine(hike))
        try JSONEncoder().encode([hike]).write(to: folder.appending(path: "hikes.json"))
        let store = HikeStore(folder: folder, inbox: folder) { _ in throw URLError(.notConnectedToInternet) }
        func fix(_ km: Double, _ s: Double) -> LiveFix {
            LiveFix(
                coordinate: place(line, km),
                accuracy: 10,
                time: (noon.timeIntervalSince1970 + s) * 1000
            )
        }
        var time = noon
        store.now = { time }
        store.position(fix(0.2, -200))
        XCTAssertNil(store.underway, "no hike is open")
        // opened on the trail, the fixes of the last minutes say at once how far it is
        store.recentFixes = { (0 ... 10).map { fix(0.5 + Double($0) * 0.01, Double($0 - 10) * 10) } }
        store.open(hike.id)
        XCTAssertEqual(try XCTUnwrap(store.underway?.ahead).km, 1.4, accuracy: 0.03)
        XCTAssertNotNil(store.underway?.ahead?.arrival)
        XCTAssertTrue(store.isAround, "the exact position is wanted")
        store.recentFixes = { [] }
        store.position(fix(0.65, 60))
        XCTAssertEqual(try XCTUnwrap(store.underway?.ahead).km, 1.35, accuracy: 0.03)
        // closed and opened again it goes on
        store.close()
        XCTAssertNil(store.underway)
        XCTAssertFalse(store.isAround, "nobody looks at it")
        store.open(hike.id)
        XCTAssertEqual(try XCTUnwrap(store.underway?.ahead).km, 1.35, accuracy: 0.03)
        XCTAssertFalse(store.look(at: noon.addingTimeInterval(120)))
        time = noon.addingTimeInterval(600)
        XCTAssertTrue(store.look(at: time), "a fix is missing")
        XCTAssertEqual(store.underway, .waiting)
        // the other way: another walk
        store.reverse()
        XCTAssertNil(store.underway)
        store.position(fix(0.65, 600))
        store.position(fix(0.6, 645))
        XCTAssertEqual(try XCTUnwrap(store.underway?.ahead).km, 0.6, accuracy: 0.03)
        XCTAssertEqual(store.underway?.ahead?.isToEnd, true)
        XCTAssertTrue(store.isAround)
        store.position(LiveFix(
            coordinate: LiveGeo.offset(place(line, 0), east: -5000, north: 0),
            accuracy: 10,
            time: (noon.timeIntervalSince1970 + 4000) * 1000
        ))
        XCTAssertFalse(store.isAround, "far from it the usual one is enough, for the battery")
    }

    /// The permission or the exact position taken away: what was known of the walk is gone, and does not come back with the last minutes' fixes.
    func testTheWalkIsForgotten() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let hike = parts, line = try XCTUnwrap(HikeLine(hike))
        try JSONEncoder().encode([hike]).write(to: folder.appending(path: "hikes.json"))
        let store = HikeStore(folder: folder, inbox: folder) { _ in throw URLError(.notConnectedToInternet) }
        store.now = { self.noon }
        func fix(_ i: Int) -> LiveFix {
            LiveFix(
                coordinate: place(line, 0.6 + Double(i) * 0.01),
                accuracy: 10,
                time: (noon.timeIntervalSince1970 + Double(i) * 10) * 1000
            )
        }
        store.recentFixes = { (-10 ... 0).map(fix) }
        store.open(hike.id)
        XCTAssertNotNil(store.underway?.ahead)
        store.know(false)
        XCTAssertNil(store.underway)
        XCTAssertFalse(store.isAround)
        XCTAssertFalse(store.look(at: noon.addingTimeInterval(200)), "no GPS is waited for")
        store.position(fix(1))
        XCTAssertNil(store.underway)
        store.close()
        store.open(hike.id)
        XCTAssertNil(store.underway)
        store.know(true)
        store.position(fix(1))
        store.position(fix(4))
        XCTAssertNotNil(store.underway)
    }

    /// The places where a trail comes nearest, looked for along all of it.
    private func nearbyAll(_ line: HikeLine, _ p: CLLocationCoordinate2D, within: Double, starts: Set<Int> = []) -> [(
        km: Double,
        d: Double
    )] {
        var out: [(km: Double, d: Double)] = [], isOpen = false, peak = 0.0
        for j in 0 ..< (line.points.count - 1) {
            peak = max(peak, LiveGeo.distM(p, line.points[j]))
            if starts.contains(j + 1) { continue }
            let (d, t) = LiveGeo.project(p, onSegment: line.points[j], line.points[j + 1])
            guard d <= within else { isOpen = false; continue }
            let at = (km: line.cum[j] + t * (line.cum[j + 1] - line.cum[j]), d: d)
            if !isOpen || peak > within || peak - max(out[out.count - 1].d, d) > 1 {
                out.append(at)
                (isOpen, peak) = (true, d)
            } else if d < out[out.count - 1].d {
                out[out.count - 1] = at
                peak = d
            }
        }
        return out
    }

    /// What lies far off is left out before anything is worked out, and the same places are found.
    func testTheSamePlacesAreFound() throws {
        let hike = parts, inParts = try XCTUnwrap(HikeLine(hike))
        var found = 0
        let lines: [(HikeLine, Set<Int>)] = [loop, back, zigzag, hairpin].map { ($0, Set<Int>()) } + [(
            inParts,
            Set(hike.starts)
        )]
        for (line, starts) in lines {
            for i in 0 ..< 400 {
                let i = Double(i), p = place(line, line.km * i / 400, east: 90 * sin(i * 2.3), north: 90 * cos(i * 1.7))
                for within in [40.0, 85] {
                    let a = line.nearby(p, within: within), b = nearbyAll(line, p, within: within, starts: starts)
                    XCTAssertEqual(a.map(\.km), b.map(\.km), "\(i)")
                    XCTAssertEqual(a.map(\.d), b.map(\.d), "\(i)")
                    found += a.count
                }
            }
        }
        XCTAssertGreaterThan(found, 1000)
    }

    /// A signed route comes with all its points, up to 10,000, and opening it goes through the fixes of the last minutes.
    func testALongTrail() {
        let long = HikeLine(points: (0 ..< 10_000).map { LiveGeo.offset(
            Self.origin,
            east: Double($0) * 5,
            north: 1000 * sin(Double($0) / 300)
        ) })
        func ms(_ body: () -> Void) -> Double {
            let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
            body()
            return Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 1e6
        }
        let far = LiveGeo.offset(Self.origin, east: -5000, north: 0)
        let walked = (0 ..< 150).map { 20 + Double($0) * 0.0012 }
        let cases: [(name: String, limit: Double, places: [CLLocationCoordinate2D])] = [
            ("far from it", 20, walked.map { _ in far }),
            ("beside it", 1.2, walked.map { place(long, $0, north: 300) }),
            (
                "on it",
                1.2,
                walked.map { place(long, $0) }
            ),
        ]
        for (name, limit, places) in cases {
            let all = ms { for p in places { _ = nearbyAll(long, p, within: 40) } },
                now = ms { for p in places { _ = long.nearby(
                    p,
                    within: 40
                ) } }
            var walk: HikeWalk?
            let followed = ms {
                for (i, p) in places.enumerated() { walk = follow(long, walk, p, 1e12 + Double(i) * 1000) }
            }
            print(String(
                format: "MEASURED %@: along all of it %.1f ms, now %.1f ms, followed %.1f ms (150 fixes, 10,000 points, unoptimised)",
                name,
                all,
                now,
                followed
            ))
            XCTAssertLessThan(now, all / limit, name)
        }
    }

    /// 1500 points and a fix a second while you walk, on the main thread.
    func testIsQuick() throws {
        let long = HikeLine(points: (0 ..< 1500).map { LiveGeo.offset(
            Self.origin,
            east: Double($0) * 13,
            north: Double($0 % 7) * 9
        ) })
        var walk: HikeWalk?
        let started = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        for i in 0 ..< 200 { walk = follow(long, walk, place(long, Double(i) * 0.05), 1e12 + Double(i) * 40_000) }
        XCTAssertNotNil(walk?.progress(on: long))
        XCTAssertLessThan(
            Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - started) / 200 / 1e6,
            5,
            "ms a fix, unoptimised"
        )
    }
}
