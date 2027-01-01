// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// How far the journey's line is pale: up to the traveller's dot, in every frame.
@MainActor struct JourneyLeadTests {
    typealias Progress = JourneyMapParts.Progress
    static let bern = CLLocationCoordinate2D(latitude: 46.95, longitude: 7.44)
    static func at(_ east: Double, _ north: Double = 0) -> CLLocationCoordinate2D {
        LiveGeo.offset(
            bern,
            east: east,
            north: north
        )
    }
    /// A walk of 200 m, a ride of 5 km with a bend, and a walk.
    static let lines: [JourneyMapParts.Line] = {
        func line(_ step: Int, _ kind: JourneyMapParts.Line.Kind, _ c: [CLLocationCoordinate2D],
                  from: Double = 0) -> JourneyMapParts.Line
        {
            JourneyMapParts.Line(
                id: "\(step).\(from)",
                kind: kind,
                step: step,
                coordinates: c,
                from: from,
                measure: .init(c)
            )
        }
        return [
            line(0, .walk, [at(-200), at(-100)]),
            line(0, .walk, [at(-100), at(0)], from: 0.1),
            line(1, .ride, [at(0), at(2500), at(2500, 2500)]),
            line(2, .walk, [at(2500, 2500), at(2600, 2500)])
        ]
    }()
    private final class Dot { var at: CLLocationCoordinate2D? }

    @Test func itEndsAtTheDotInEveryFrame() throws {
        let lead = JourneyLead(), dot = Dot()
        lead.dot = { dot.at }
        lead.show(Self.lines)
        // The journey says once a second where they are, in steps of 10 m and 40 m behind them; the dot glides at 30 m/s, some metres beside the line.
        var last = -1.0
        for f in 0 ... 600 {
            let t = Double(f) / 60, m = 500 + 30 * t
            if f % 60 == 0 { lead.go(to: Progress(step: 1, km: ((m - 40) / 10).rounded() / 100), now: t) }
            dot.at = Self.at(m, 6)
            let p = try #require(lead.at(t))
            #expect(abs(p.km * 1000 - m) < 0.5, "at \(t) s it ends \(p.km * 1000 - m) m before the dot")
            #expect(p.km > last && (last < 0 || p.km - last < 0.0006))
            last = p.km
        }
    }

    /// No position: by the timetable, which has another word once a second.
    @Test func withoutADotItGoesOnEvenly() throws {
        let lead = JourneyLead()
        lead.show(Self.lines)
        var steps: [Double] = [], last: Double?
        for f in 0 ... 600 {
            let t = Double(f) / 60
            if f % 60 == 0 { lead.go(to: Progress(step: 1, km: 1 + t * 0.03), now: t) }
            let km = try #require(lead.at(t)).km
            if let last, t > 1 { steps.append((km - last) * 1000) }
            last = km
        }
        #expect(steps.allSatisfy { (0.3 ... 0.7).contains($0) }, "\(steps.min()!)...\(steps.max()!)")
    }

    /// The dot leaves the way, and comes back to it: no jump either time. With Reduce Motion it is there at once, and nothing goes on by itself.
    @Test func itComesToTheDotSoftly() throws {
        for isCalm in [false, true] {
            let lead = JourneyLead(), dot = Dot()
            lead.dot = { dot.at }
            lead.isCalm = { isCalm }
            lead.show(Self.lines)
            lead.go(to: Progress(step: 1, km: 1), now: 0)
            var all: [Double] = []
            for f in 60 ... 360 {
                dot.at = (120 ..< 240).contains(f) ? Self.at(1200, 400) : Self.at(1200, 3)
                all.append(try #require(lead.at(Double(f) / 60)).km * 1000)
            }
            #expect(abs(all[59] - 1200) < 0.1 && abs(all[170] - 1000) < 0.1 && abs(all[300] - 1200) < 0.1)
            let most = zip(all, all.dropFirst()).map { abs($1 - $0) }.max()!
            #expect(isCalm ? most > 199 : most < 12, "\(most)")
            #expect(!lead.isMoving(10))
            if isCalm { #expect(!lead.isMoving(2.05)) }
        }
    }

    /// A way that comes by the same place twice: the piece they are on, not the nearest of all.
    @Test func ofAWayThatCrossesItselfItIsThePieceTheyAreOn() throws {
        let c = [Self.at(0), Self.at(8000), Self.at(8000, 4000), Self.at(4000, 4000), Self.at(4000, -4000)],
            lead = JourneyLead()
        lead.show([JourneyMapParts.Line(id: "1", kind: .ride, step: 0, coordinates: c, measure: .init(c))])
        lead.dot = { Self.at(4000, 2) }
        lead.go(to: Progress(step: 0, km: 3.9), now: 0)
        #expect(abs(try #require(lead.at(1)).km - 4) < 0.01)
        lead.go(to: Progress(step: 0, km: 20.1), now: 2)
        _ = lead.at(4)
        #expect(abs(try #require(lead.at(5)).km - 20) < 0.01)
    }

    /// Real rides of 24 December 2026, the engine's ways.
    private struct Rides: Decodable {
        struct Ride: Decodable { var name: String, ways: [Int] }
        struct Way: Decodable { var path: String }
        var rides: [Ride], ways: [Way]
    }

    /// Through the Lötschberg line's spiral at Mitholz and up the hairpins of two mountain roads, where the way comes by the same place again, tens of metres higher: the fixes some metres beside it, and the journey as much as 400 m off.
    @Test func inASpiralItStaysOnTheTimeRoundTheyAreOn() throws {
        let f: Rides = try RepoFiles.json("apps/ios/SantiagoTests/Fixtures/ride-heights.json")
        var close = 0, wrongByTheNearest = 0
        for (name, long) in [
            ("RE1 Frutigen", 12.9),
            ("RE1 Goppenstein", 11.3),
            ("604 Silvaplana", 5.7),
            ("624 Naters", 4.3)
        ] {
            let ways = try #require(f.rides.first { $0.name.hasPrefix(name) }).ways
                .map { EncodedPath(f.ways[$0].path).line }
            let points = try #require(ways.first { abs($0.lengthKm - long) < 0.15 }).points, line = LiveLine(points),
                lead = JourneyLead()
            var dot: CLLocationCoordinate2D?, worst = 0.0, had = 0.0
            lead.dot = { dot }
            lead.show([JourneyMapParts.Line(
                id: "1",
                kind: .ride,
                step: 0,
                coordinates: points,
                measure: .init(points)
            )])
            for (n, km) in stride(from: 0.5, to: line.lengthKm - 0.5, by: 0.02).enumerated() {
                let p = try #require(line.point(atKm: km)), a = Double(n) * 2.4
                dot = LiveGeo.offset(p, east: 14 * cos(a), north: 14 * sin(a))
                if n % 10 == 0 { had = km + 0.4 * sin(Double(n) / 50); lead.go(
                    to: Progress(step: 0, km: had),
                    now: Double(n)
                ) }
                worst = max(worst, abs(try #require(lead.at(Double(n))).km - km))
                // (how it is for whoever takes the nearest within 3 km of where the journey has them)
                let other = stride(from: max(0, had - 3), to: min(line.lengthKm, had + 3), by: 0.005)
                    .filter { abs($0 - km) > 0.3 }.compactMap { k in line.point(atKm: k).map { LiveGeo.distM(
                        $0,
                        dot!
                    ) } }.min() ?? 99
                if other < 60 { close += 1 }
                if other < LiveGeo.distM(p, dot!) - 1 { wrongByTheNearest += 1 }
            }
            #expect(worst < 0.1, "\(name): \(worst) km off")
        }
        #expect(
            close > 20 && wrongByTheNearest > 0,
            "\(close) places near another time round, \(wrongByTheNearest) nearer to that"
        )
    }

    /// Hours without a fix, then one: as far on as the journey says, not where the last one was.
    @Test func afterALongTimeWithoutADotItIsWhereTheJourneyHasThem() throws {
        // (out and back on the same rails)
        let c = [Self.at(0), Self.at(2000), Self.at(0, 1)], lead = JourneyLead(), dot = Dot()
        lead.dot = { dot.at }
        lead.show([JourneyMapParts.Line(id: "1", kind: .ride, step: 0, coordinates: c, measure: .init(c))])
        dot.at = Self.at(1000)
        lead.go(to: Progress(step: 0, km: 1), now: 0)
        #expect(abs(try #require(lead.at(2)).km - 1) < 0.01)
        dot.at = nil
        lead.go(to: Progress(step: 0, km: 3.1), now: 100)
        _ = lead.at(102)
        dot.at = Self.at(1000)
        _ = lead.at(103)
        #expect(abs(try #require(lead.at(105)).km - 3) < 0.01)
    }
}
