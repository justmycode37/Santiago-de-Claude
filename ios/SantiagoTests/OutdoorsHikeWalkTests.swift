// LOGIC_TEST
import CoreLocation
import XCTest
@testable import Santiago

/// How far along a hike you are, against the web's cases (tools/test_extensions.mts, "a hike: …").
final class OutdoorsHikeWalkTests: XCTestCase {
    private nonisolated static let origin = CLLocationCoordinate2D(latitude: 47, longitude: 8)

    /// A trail in kilometres east and north of 8, 47, with a point every 20 m.
    private nonisolated static func trail(_ xy: (Double, Double)...) -> LiveLine {
        let corners = LiveLine(xy.map { LiveGeo.offset(origin, east: $0.0 * 1000, north: $0.1 * 1000) }), n = Int((corners.lengthKm / 0.02).rounded())
        return LiveLine((0...n).map { corners.point(atKm: corners.lengthKm * Double($0) / Double(n))! })
    }
    /// 8 km round; 4 km there and back; 3 legs 30 m apart; legs 150 m long, 15 m apart.
    private static let loop = trail((0, 0), (2, 0), (2, 2), (0, 2), (0, 0))
    private static let back = trail((0, 0), (4, 0), (0, 0))
    private static let hairpin = trail((0, 0), (1, 0), (1, 0.03), (0, 0.03), (0, 0.06), (1, 0.06))
    private static let zigzag = trail((-0.5, 0), (0.15, 0), (0.15, 0.015), (0, 0.015), (0, 0.03), (0.15, 0.03), (0.15, 0.045), (0, 0.045), (0, 0.06), (0.5, 0.06))

    private struct Stretch {
        var from: Double, to: Double, gapS = 10.0
        init(_ from: Double, _ to: Double, after gapS: Double = 10) { (self.from, self.to, self.gapS) = (from, to, gapS) }
    }
    private typealias Walked = (walk: HikeWalk, seen: [HikeWalk.Progress?])

    /// Walks the stretches one after the other at 4 km/h, a fix every 10 s and a few metres off; `after`: how long the phone was away before.
    private func walk(_ line: LiveLine, _ stretches: [Stretch], from start: HikeWalk? = nil) throws -> Walked {
        var walk = start, t = start?.seen ?? 1e12, i = 0.0, seen: [HikeWalk.Progress?] = []
        for s in stretches {
            t += (s.gapS - 10) * 1000
            let n = max(1, Int((abs(s.to - s.from) / (4.0 / 360)).rounded()))
            for k in 0...n {
                i += 1
                t += 10_000
                let on = try XCTUnwrap(line.point(atKm: s.from + (s.to - s.from) * Double(k) / Double(n)))
                walk = HikeWalk.after(walk, fix(LiveGeo.offset(on, east: 6 * sin(i), north: 6 * cos(i * 1.7)), t), on: line)
                seen.append(walk?.progress(on: line))
            }
        }
        return (try XCTUnwrap(walk), seen)
    }
    private func fix(_ at: CLLocationCoordinate2D, _ time: Double, accuracy: Double = 10) -> LiveFix { LiveFix(coordinate: at, accuracy: accuracy, time: time) }

    private func says(_ p: HikeWalk.Progress?) -> String {
        p.map { String(format: "%.1f", $0.left) + ($0.way == .toEnd ? " to the end" : " to the start") + ($0.hasArrived ? ", there" : "") } ?? "unsure"
    }
    private func says(_ line: LiveLine, _ stretches: Stretch..., from start: HikeWalk? = nil) throws -> String {
        try says(walk(line, stretches, from: start).seen.last!)
    }

    func testLoopsAndThereAndBack() throws {
        let loop = Self.loop, back = Self.back
        for (from, to, want) in [(0, 0, "8.0 to the end"), (0, 3, "5.0 to the end"), (0, 8, "0.0 to the end, there"), (8, 7, "7.0 to the start"), (5, 6, "2.0 to the end"), (6, 5, "5.0 to the start"),
                                 // Halfway, both ways have the same way left, but not the same climb: not said before you move.
                                 (4, 4, "unsure"), (4, 4.2, "3.8 to the end"), (4, 3.8, "3.8 to the start")] as [(Double, Double, String)] {
            XCTAssertEqual(try says(loop, .init(from, to)), want, "round, \(from) to \(to)")
        }
        for (from, to, want) in [(0, 0, "8.0 to the end"), (0, 3, "5.0 to the end"), (0, 5, "3.0 to the end"), (0, 8, "0.0 to the end, there"), (2, 2, "unsure"), (2, 2.2, "5.8 to the end"), (6, 6.2, "1.8 to the end")] as [(Double, Double, String)] {
            XCTAssertEqual(try says(back, .init(from, to)), want, "there and back, \(from) to \(to)")
        }
        // At the far end of the trail, then back the way you came.
        let seen = try walk(loop, [.init(4, 8), .init(8, 8), .init(8, 7.8)]).seen, there = try XCTUnwrap(seen.firstIndex { $0?.hasArrived == true })
        XCTAssertGreaterThan(there, 0)
        XCTAssertTrue(seen[there...].allSatisfy { p in p.map { $0.hasArrived || $0.way == .toStart || $0.left < 0.15 } ?? true })
        XCTAssertEqual(says(seen.last!), "7.8 to the start")
        // Turned round before the far end: what is left is the way back, not the way on.
        XCTAssertEqual(try says(back, .init(0, 3), .init(3, 2)), "2.0 to the start")
        XCTAssertEqual(try says(Self.hairpin, .init(0, 1.56)), "1.5 to the end")
        XCTAssertEqual(try says(Self.hairpin, .init(0, 2.56)), "0.5 to the end")
    }

    func testNeverAWrongNumberOnTheWay() throws {
        for (name, line, to) in [("round", Self.loop, 8), ("there and back", Self.back, 8), ("hairpin", Self.hairpin, 3.06), ("zigzag", Self.zigzag, 1.66)] as [(String, LiveLine, Double)] {
            let seen = try walk(line, [.init(0, to)]).seen
            let wrong = seen.enumerated().count { k, p in p.map { abs(line.lengthKm - to * Double(k) / Double(seen.count - 1) - $0.left) > 0.12 } == true }
            XCTAssertEqual(wrong, 0, name)
            XCTAssertGreaterThan(Double(seen.count { $0 != nil }), Double(seen.count) * 0.9, name)
        }
    }

    func testOutOfThePocket() throws {
        let loop = Self.loop, back = Self.back
        // Away for 45 min: 3 km on, past the far end; or for 5 min only: 300 m on, still before it.
        XCTAssertEqual(try says(back, .init(0, 1), .init(4, 4, after: 2700)), "4.0 to the end")
        XCTAssertEqual(try says(back, .init(0, 2.8), .init(5.8, 5.8, after: 2700)), "2.2 to the end")
        XCTAssertEqual(try says(back, .init(0, 3.4), .init(3.7, 3.7, after: 270)), "4.3 to the end")
        // Ten minutes later at a place passed both ways: 100 m on after a rest, or already on the way back? Not said until you walk on.
        XCTAssertEqual(try says(back, .init(0, 3.5), .init(3.6, 3.6, after: 600)), "unsure")
        XCTAssertEqual(try says(back, .init(0, 3.5), .init(3.6, 3.8, after: 600)), "4.2 to the end")
        XCTAssertEqual(try says(back, .init(0, 3.5), .init(4.4, 4.6, after: 600)), "3.4 to the end")
        // Opened at a loop's start, then in the pocket: walked the other way, or fast the signed way? Not said until you walk on.
        XCTAssertEqual(try says(loop, .init(0, 0), .init(5, 5, after: 3600)), "unsure")
        XCTAssertEqual(try says(loop, .init(0, 0), .init(5, 4.8, after: 3600)), "4.8 to the start")
        XCTAssertEqual(try says(loop, .init(0, 0), .init(3, 3.2, after: 3600)), "4.8 to the end")
        // ... also where the loop ends 20 m from its start, or is a small one at the far end.
        XCTAssertEqual(try says(Self.trail((0, 0), (2, 0), (2, 2), (0, 2), (0, 0.02)), .init(0, 0), .init(5, 5, after: 3600)), "unsure")
        XCTAssertEqual(try says(Self.trail((0, 0), (4, 0), (4.3, 0.3), (4.6, 0), (4.3, -0.3), (4, 0), (0, 0)), .init(0, 0), .init(5, 5, after: 3600)), "unsure")
    }

    /// The end of a loop is 70 m from its start: going on to the start (or, the other way round, to the end) is not setting off again.
    func testALoopThatEndsBesideItsStart() throws {
        let wide = Self.trail((0, 0), (2, 0), (2, 2), (0, 2), (0, 0.07)), whole = wide.lengthKm
        XCTAssertEqual(try says(wide, .init(0, 0), .init(5, 5, after: 3600)), "unsure")
        XCTAssertEqual(try says(wide, .init(0, 0), .init(5, 4.8, after: 3600)), "4.8 to the start")
        for (from, to, y) in [(whole - 1, whole, (70.0, 0.0)), (1, 0, (0, 70))] as [(Double, Double, (Double, Double))] {
            var w = try walk(wide, [.init(from, to)]).walk
            for i in 0...12 {
                let at = LiveGeo.offset(Self.origin, east: 0, north: y.0 + (y.1 - y.0) * min(1, Double(i) / 7))
                w = try XCTUnwrap(HikeWalk.after(w, fix(at, w.seen + 10_000), on: wide))
            }
            XCTAssertEqual(w.progress(on: wide)?.hasArrived, true, "\(from) to \(to): \(says(w.progress(on: wide)))")
        }
    }

    func testRests() throws {
        let loop = Self.loop, back = Self.back
        // With a steady GPS: an hour later at the very place it was last seen at, on the way back by now? But a rest seen all along is no time to have walked in.
        let up = try walk(back, [.init(0, 3.5)]).walk
        func still(_ w: HikeWalk, _ s: Double) throws -> HikeWalk { try XCTUnwrap(HikeWalk.after(w, fix(w.matched.at, w.time + s * 1000), on: back)) }
        XCTAssertNil(try still(up, 3600).progress(on: back))
        let rested = try (0..<60).reduce(up) { w, _ in try still(w, 10) }
        XCTAssertEqual(says(rested.progress(on: back)), "4.5 to the end")
        XCTAssertTrue(try walk(back, [.init(3.5, 3.7)], from: rested).seen.allSatisfy { $0.map { $0.left > 4.2 } == true })
        // An hour on a bench by the trail changes nothing.
        let bench = try walk(loop, [.init(0, 3)] + Array(repeating: .init(3, 3), count: 180)).seen
        XCTAssertTrue(bench.suffix(300).allSatisfy { p in p.map { abs($0.left - 5) < 0.05 && $0.way == .toEnd } == true })
    }

    func testOffTheTrail() throws {
        let loop = Self.loop, back = Self.back, walk3 = try walk(loop, [.init(0, 3)]).walk
        func beside(_ km: Double, _ m: Double) -> CLLocationCoordinate2D { LiveGeo.offset(loop.point(atKm: km)!, east: m, north: 0) }
        let hut = try XCTUnwrap(HikeWalk.after(walk3, fix(beside(3, 200), walk3.time + 300_000), on: loop))
        XCTAssertEqual(try XCTUnwrap(hut.offM), 200, accuracy: 15)
        XCTAssertEqual(says(hut.progress(on: loop)), "5.0 to the end")
        let on = try walk(loop, [.init(3.1, 3.2, after: 1800)], from: hut)
        XCTAssertEqual(says(on.seen.last!), "4.8 to the end")
        XCTAssertNil(on.walk.offM)
        // Out of the pocket beside the trail: not where it was last seen.
        let seenOff = try XCTUnwrap(HikeWalk.after(walk3, fix(beside(3, 200), walk3.time + 30_000), on: loop))
        let later = try XCTUnwrap(HikeWalk.after(seenOff, fix(beside(3.2, 200), walk3.time + 900_000), on: loop))
        XCTAssertEqual([hut, seenOff, later].map { $0.unseenMs > 0 }, [true, false, true])
        // A quarter of an hour beside the trail, seen all along, then back on it 90 m earlier: not on the way back.
        let up = try walk(back, [.init(0, 3.5)]).walk, aside = LiveGeo.offset(up.matched.at, east: 0, north: 70)
        let away = try (0..<90).reduce(up) { w, _ in try XCTUnwrap(HikeWalk.after(w, fix(aside, w.seen + 10_000), on: back)) }
        XCTAssertGreaterThan(try XCTUnwrap(away.offM), 60)
        let again = try walk(back, [.init(3.41, 3.6)], from: away)
        XCTAssertNil(again.walk.offM)
        XCTAssertEqual(says(again.seen.last!), "4.4 to the end")
        XCTAssertTrue(again.seen.allSatisfy { p in p.map { $0.left > 4.2 } ?? true })
        // Too coarse to use, or never on the trail: nothing.
        XCTAssertEqual(HikeWalk.after(walk3, fix(beside(5, 0), walk3.time + 10_000, accuracy: 200), on: loop)?.seen, walk3.seen)
        XCTAssertNil(HikeWalk.after(nil, fix(beside(3, 900), 1, accuracy: 5), on: loop))
    }

    // MARK: Heights

    /// 1 km straight in 2 points, then 1 km of bends in 598 that the line swisstopo is asked along cuts short.
    func testHeightsAreWhereTheyWereMeasured() throws {
        let bends = (0..<598).map { i in
            let at = LiveGeo.offset(Self.origin, east: i % 2 == 1 ? 1.5 : 0, north: 1000 + Double(i) * 0.7)
            return HikePoint(at.longitude, at.latitude, 500 + Double(i))
        }
        let hike = Hike(id: "g:1", name: "", stretch: "", points: [HikePoint(8, 47)] + bends), all = 1000 + 597 * 0.7
        let p = try XCTUnwrap(HikeProfile.measured([0, 500, 1000, all].map { ($0 / all, 500) }, along: hike)), own = try XCTUnwrap(HikeProfile.own(hike))
        XCTAssertGreaterThan(hike.km, 1.9)
        for (sample, want) in zip(p.samples, [0, 0.5, 1, hike.km]) { XCTAssertEqual(sample.km, want, accuracy: 0.02) }
        XCTAssertEqual(p.samples[3].km, hike.km, accuracy: 1e-9)
        XCTAssertEqual(own.samples[0].km, 1, accuracy: 0.01)
        XCTAssertEqual(own.samples.last?.km ?? 0, hike.km, accuracy: 1e-9)
    }

    private func profile(_ samples: [(Double, Double)], starts: [Int] = []) -> HikeProfile {
        HikeProfile(samples: samples.map { .init(km: $0.0, height: $0.1, at: SportPoint(8, 47 + $0.0 / 111)) }, starts: starts)
    }

    func testTheHeightsAheadEitherWay() {
        let p = profile([(0, 500), (1, 700), (3, 600), (4, 900)])
        for (km, way, want) in [(0, HikeWalk.Way.toEnd, [500, 700, 600, 900]), (2, .toEnd, [650, 600, 900]), (2, .toStart, [650, 700, 500]), (4, .toEnd, [900]), (4, .toStart, [900, 600, 700, 500])] as [(Double, HikeWalk.Way, [Double])] {
            XCTAssertEqual(p.ahead(from: km, way).samples.map(\.height), want, "\(km), \(way)")
        }
        XCTAssertEqual([p.ahead(from: 2, .toEnd).climb.up, p.ahead(from: 2, .toEnd).climb.down], [300, 50])
        // What is between two parts is not climbed, wherever you are.
        let parts = profile([(0, 500), (1, 600), (1, 1000), (2, 1100)], starts: [2])
        for (km, up) in [(0, 200), (0.5, 150), (1, 100), (1.5, 50), (2, 0)] as [(Double, Int)] {
            let ahead = parts.ahead(from: km, .toEnd).climb, back = parts.ahead(from: km, .toStart).climb
            XCTAssertEqual([ahead.up, ahead.down], [up, 0], "\(km)")
            XCTAssertEqual([back.up, back.down], [0, 200 - up], "\(km), back")
        }
    }

    // MARK: What the card says

    /// 11.1 km straight north, 1100 m up.
    private let hike = Hike(id: "g:1", name: "", stretch: "", points: (0...100).map { HikePoint(8, 47 + Double($0) / 1000, 500 + Double($0) * 11) })

    private func now(_ hike: Hike? = nil, km: (Double, Double) = (0, 5), kmh: Double = 4.7, heights: Bool = true, lateS: Double = 0,
                     then: (LiveLine, HikeWalk) throws -> HikeWalk = { $1 }) throws -> HikeNow? {
        let hike = hike ?? self.hike, line = try XCTUnwrap(HikeNow.line(of: hike)), w = try then(line, walk(line, [.init(km.0, km.1)]).walk)
        return HikeNow(hike, on: line, w, profile: heights ? HikeProfile.own(hike) : nil, lastFix: w.seen, walkKmh: kmh, now: Date(timeIntervalSince1970: w.seen / 1000 + lateS))
    }

    func testTheCardOnTheWay() throws {
        let n = try XCTUnwrap(now()), ahead = try XCTUnwrap(n.ahead)
        XCTAssertEqual(n.notes.first, "5.0 km from the start")
        XCTAssertEqual(ahead.km, 6.1, accuracy: 0.05)
        XCTAssertEqual(Double(try XCTUnwrap(ahead.up)), 605, accuracy: 10)
        XCTAssertEqual(ahead.down, 0)
        // (605 m up: 121 min, and half of the 92 min for 6.1 km)
        XCTAssertEqual(n.notes.last, "2 h 45 min to go")
        XCTAssertEqual(try now(kmh: 3)?.notes.last, "4 h 20 min to go")
        XCTAssertEqual(ahead.arrival.map { $0.timeIntervalSince1970.truncatingRemainder(dividingBy: 300) }, 0)
        XCTAssertNil(try now(kmh: 0.5)?.ahead?.arrival, "another day")
        // the other way
        let back = try XCTUnwrap(now(km: (11.1, 5)))
        XCTAssertEqual(back.notes.first, "6.1 km from the end")
        XCTAssertEqual(back.ahead?.way, .toStart)
        XCTAssertEqual(back.ahead?.up, 0)
        // without heights: the way only
        let flat = try XCTUnwrap(now(heights: false))
        XCTAssertEqual(flat.notes, ["5.0 km from the start"])
        XCTAssertEqual([flat.ahead?.up, flat.ahead?.down], [nil, nil])
        XCTAssertNil(flat.ahead?.arrival)
        XCTAssertEqual(try now(km: (0, 11.1))?.notes, ["You have reached the end."])
        XCTAssertEqual(try now(km: (11.1, 0))?.notes, ["You have reached the start."])
    }

    func testTheCardWhereItIsNotKnown() throws {
        XCTAssertEqual(try now(lateS: 91)?.notes, ["Waiting for GPS…"])
        XCTAssertNotNil(try now(lateS: 80)?.ahead)
        XCTAssertEqual(try now(km: (5, 5))?.notes, ["Walk on a little to see how far is left."])
        func aside(_ m: Double, for s: Double) throws -> HikeNow? {
            try now { line, w in
                try (0..<Int(s / 5)).reduce(w) { w, _ in try XCTUnwrap(HikeWalk.after(w, fix(LiveGeo.offset(w.matched.at, east: m, north: 0), w.seen + 5000), on: line)) }
            }
        }
        XCTAssertEqual(try aside(150, for: 10)?.notes.first, "5.0 km from the start", "a moment beside the trail is the GPS")
        XCTAssertEqual(try aside(150, for: 30)?.notes.prefix(2), ["Off the trail", "5.0 km from the start"])
        XCTAssertNotNil(try aside(150, for: 30)?.ahead)
        XCTAssertEqual(try aside(400, for: 30)?.notes, ["Off the trail"])
        XCTAssertNil(try aside(1100, for: 30))
    }

    /// The gaps between the parts of a file: known where they are, they are left out; else nothing is said where they are much of it.
    func testAFileWithGaps() throws {
        func part(_ lat: Double) -> [HikePoint] { (0...50).map { HikePoint(8, lat + Double($0) / 1000, 500 + Double($0)) } }
        let points = part(47) + part(47.1), gap = LiveGeo.distKm(points[50].at.coordinate, points[51].at.coordinate)
        let known = Hike(id: "g:1", name: "", stretch: "", points: points, gapKm: gap, starts: [51]), unknown = Hike(id: "g:1", name: "", stretch: "", points: points, gapKm: gap)
        XCTAssertEqual(try XCTUnwrap(HikeNow.line(of: known)).lengthKm, known.km, accuracy: 1e-6)
        XCTAssertNil(HikeNow.line(of: unknown))
        XCTAssertNotNil(HikeNow.line(of: Hike(id: "g:1", name: "", stretch: "", points: points, gapKm: 0.3)))
        let n = try XCTUnwrap(now(known, km: (6, 8)))
        XCTAssertEqual(n.notes.first, "8.0 km from the start")
        XCTAssertEqual(try XCTUnwrap(n.ahead).km, known.km - 8, accuracy: 0.05)
        XCTAssertEqual(Double(try XCTUnwrap(n.ahead?.up)), (known.km - 8) / 5.56 * 50, accuracy: 4)
    }
}
