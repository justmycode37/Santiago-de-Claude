// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// A recorded ride (`RideLog`) tells enough to go through it again. All rides here are made up (`OwnRides`): a real one never comes into the repository.
/// One's own is gone through again with `RIDE_LOG=/path/ride-….jsonl apps/ios/scripts/test-logic.sh --filter RideLogTests` (docs/live.md).
struct RideLogTests {
    init() throws {
        try RulesDoor.open()
    }

    /// Goes through a recording again, and says at each moment that was written what is thought now.
    static func replay(_ all: [(t: Double, what: RideLog.Event)],
                       _ each: (Double, _ then: RideLog.Said, _ now: RideLog.Said) -> Void)
    {
        var tracker = OwnTracker(), shown = -Double.infinity, map = RideLog.Stands()
        for (t, what) in all {
            // (the map asks for it in every frame)
            if t - shown < 120 { while shown < t - 1 { shown += 1; _ = tracker.show(at: shown) } }
            shown = t
            switch what {
            case .fix(let f, let asked):
                map.take(asked)
                tracker.take(
                    f,
                    stands: map.told,
                    shown: { id in asked.shown.last { $0.id == id }.map { ($0.seq, $0.share) } }, dot: asked.dot
                )
            case .know(let near): tracker.know(near, at: t)
            case .plan(let p): tracker.plan(p)
            case .walks: _ = tracker.walks(at: t, isProven: true)
            case .steps(let n, let up): tracker.step(n, up: up, at: t)
            case .reset:
                let plan = tracker.plan
                tracker = OwnTracker()
                tracker.plan(plan)
            case .said(let then): each(t, then, tracker.said(at: t))
            case .head, .isInFront: break
            }
        }
    }

    /// A made-up ride as the app would have written it.
    private static func record(_ w: OwnRides) -> (file: Data, said: [RideLog.Said]) {
        var tracker = OwnTracker(), writer = RideLog.Writer(), out = Data(), all: [RideLog.Said] = [], told = -99.0,
            plan: String?
        out += writer.write(.head(.init(app: "1 (1)", system: "1", began: w.opens)), at: w.opens)
        var shown = -Double.infinity
        for f in w.fixes {
            let t = f.fix.time / 1000
            // (the map asks for it in every frame)
            if t - shown < 120 { while shown < t - 1 { shown += 1; _ = tracker.show(at: shown) } }
            shown = t
            if t - told > 15 {
                told = t
                if let p = w.plans.last(where: { $0.t <= t }), p.id != plan,
                   let v = w.told.first(where: { $0.id == p.id })
                {
                    plan = p.id
                    let p = OwnTracker.Plan(id: v.id, hops: v.hops(t), length: v.length, isSure: p.isSure, to: p.to)
                    tracker.plan(p)
                    out += writer.write(.plan(p), at: t)
                }
                let near = w.told.compactMap { $0.near(t) }
                out += writer.write(.know(near.filter(tracker.looksAt)), at: t)
                tracker.know(near, at: t)
            }
            // (the map has them where the engine does)
            var asked = RideLog.Asked()
            tracker.take(
                f.fix,
                shown: { id in
                    guard let hop = w.told.first(where: { $0.id == id })?.hops(t).last(where: { $0.dep <= t })
                    else { return nil }
                    let share = min(1, (t - hop.dep) / max(1, hop.arr - hop.dep))
                    asked.shown.append((id, hop.nextSeq, share))
                    return (hop.nextSeq, share)
                }
            )
            out += writer.write(.fix(f.fix, asked), at: t)
            let said = tracker.said(at: t), line = writer.write(.said(said), at: t)
            if !line.isEmpty { all.append(said) }
            out += line
        }
        return (out, all)
    }

    @Test(arguments: 1 ... 12) func aRideGoneThroughAgainComesToTheSame(_ seed: Int) {
        let (file, said) = Self.record(OwnRides(seed)), all = RideLog.read(file)
        var n = 0, others = 0
        Self.replay(all) { _, then, now in
            #expect(then == said[n])
            n += 1
            if then.id != now.id || abs((then.middle ?? 0) - (now.middle ?? 0)) > 15 { others += 1 }
        }
        #expect(n == said.count && n > 10)
        #expect(others == 0, "\(others) of \(n)")
        print("LOG \(seed): \(file.count / 1000) kB for \(Int(all.last!.t - all[0].t)) s, others \(others) of \(n)")
    }

    /// What stays the same is not written again: an answer with nothing new is a line of numbers.
    @Test func whatStaysTheSameIsWrittenOnce() {
        var w = RideLog.Writer()
        let hop = VehicleHop(
            from: .init(latitude: 47, longitude: 8), to: .init(latitude: 47.01, longitude: 8), dep: 10, arr: 90,
            nextSeq: 3,
            way: HopWayData(path: "_p~iF~ps|U_ulLnnqC", side: TrackSide(right: 1.7)), mode: .bus
        )
        var near = OwnTracker.Near(id: "a|2026-01-01", hop: hop, length: 12)
        let first = w.write(.know([near]), at: 20)
        near.hop.frac = 0.5
        let second = w.write(.know([near]), at: 35)
        #expect(second.count < 60 && first.count > 5 * second.count)
        near.hop.arr = 120
        let third = w.write(.know([near]), at: 50)
        let all = RideLog.read(first + second + third).compactMap { e in
            if case .know(let v) = e.what { v.first } else { nil }
        }
        #expect(all.map(\.hop.arr) == [90, 90, 120])
        #expect(all.allSatisfy { $0.id == "a|2026-01-01" && $0.length == 12 && $0.hop.way?.path == hop.way?.path })
    }

    /// The app may end at any moment, and a later one may write what this one does not know.
    @Test func aLineCutOffIsLeftOut() {
        var w = RideLog.Writer()
        let f = LiveFix(coordinate: .init(latitude: 47, longitude: 8), accuracy: 5, time: 1000)
        let a = w.write(.fix(f), at: 1), b = w.write(.fix(f), at: 2)
        #expect(RideLog.read(a + b).count == 2)
        #expect(RideLog.read(a + b.dropLast(9)).count == 1)
        #expect(RideLog.read(a + Data("{\"t\":3,\"new\":1}\nnothing\n".utf8) + b).count == 2)
        #expect(RideLog.read(Data()).isEmpty)
    }

    /// A train's way as it is laid on its tracks, with how it runs there, is the same again.
    @Test func aWayComesBackAsItWas() throws {
        let line = LiveLine(
            [.init(latitude: 47, longitude: 8), .init(latitude: 47.05, longitude: 8.01)],
            levels: [0, 1]
        )
        let motion = HopMotion(accel: 0.6, brake: 0.6, cruise: 30, lenM: 5600)
        var way = HopWayData(start: 0.1, end: 0.9, motion: motion)
        let survey = WaySurvey(sea: [], limits: [0, 16, 28])
        let p = EncodedPath("abc", side: TrackSide(from: .init(line.points[0]), right: 2), laid: line, survey: survey)
        way.path = p
        way.beyond = .init(start: p, end: p, before: nil, after: 35.5)
        var hop = VehicleHop(
            from: line.points[0],
            to: line.points[1],
            dep: 0,
            arr: 260,
            nextSeq: 1,
            way: way,
            mode: .rail
        )
        hop.marks = [nil, line.points[1], nil]
        hop.likely = .init(basis: 2, category: "IC", observedKind: 3, observedSeq: 4)
        var w = RideLog.Writer()
        guard case .know(let all)? = RideLog.read(w.write(.know([.init(id: "a", hop: hop, length: 200)]), at: 0)).first?
            .what
        else { return #expect(Bool(false)) }
        let back = try #require(all.first?.hop.way)
        #expect(back.motion == way.motion && back.path == way.path && back.path?.side == p
            .side)
        #expect(back.path?.line.levels == [0, 1])
        #expect(back.beyond == way.beyond && back.start == 0.1 && back.end == 0.9)
        #expect(back.told == nil && back.path?.survey?.limits == survey.limits)
        let told = try #require(all.first?.hop)
        #expect(told.likely == hop.likely && told.marks.map { $0?.latitude } == [nil, 47.05, nil])
        #expect(abs((back.path?.line.lengthKm ?? 0) - line.lengthKm) < 1e-5)
    }

    /// What an old recording says of how each ran and where it stood is what the rules go by then: else it is worked out.
    @Test func anOldRecordingIsTakenAsItIs() throws {
        func ways(_ version: Int, run: String) throws -> HopWayData {
            let lines = [
                #"{"t":0,"head":{"version":\#(version),"app":"1","system":"1","began":0}}"#,
                #"{"t":0,"path":{"text":"_p~iF~ps|U_ulLnnqC","isPlain":true}}"#,
                #"{"t":1,"near":[{"n":0,"id":"a","length":200,"isLive":true,"hop":{"from":{"lat":47,"lon":8},"to":{"lat":47.1,"lon":8},"dep":0,"arr":90,"seq":1,"mode":1,"name":"","way":{"path":0,"start":0,"end":1,"motion":[0.5,0.5,30,5000]\#(run)}}}]}"#
            ]
            for case (_, .know(let all)) in RideLog.read(Data(lines.joined(separator: "\n").utf8)) {
                return try #require(all.first?.hop.way)
            }
            throw CocoaError(.coderReadCorrupt)
        }
        let table = [[0.0, 1], [0, 1], [1, 1]]
        #expect(try ways(1, run: #","run":[[0,1],[0,1],[1,1]]"#).told == table)
        #expect(try ways(1, run: "").told == [])
        #expect(try ways(2, run: "").told == nil)
        var stands = RideLog.Stands()
        #expect(stands.told == nil)
        stands.take(.init(stands: [("a", 1000, 980)]))
        #expect(stands.told?("a", 1002) == 982 && stands.told?("a", 2000) == 2000)
    }

    /// Just after the start, or after they got out, there is no good fix yet: what is told then may count as soon as they go.
    @Test func whatMayCountLaterIsWrittenToo() throws {
        let zero = CLLocationCoordinate2D(latitude: 47, longitude: 8)
        func near(_ m: Double) -> OwnTracker.Near {
            let at = LiveGeo.offset(zero, east: m, north: 0)
            return .init(id: "\(m)", hop: VehicleHop(from: at, to: at, dep: 0, arr: 9, nextSeq: 1), length: 100)
        }
        var tracker = OwnTracker()
        #expect(tracker.looksAt(near(90000)))
        tracker.take(LiveFix(coordinate: zero, accuracy: 300, time: 1000))
        #expect(tracker.looksAt(near(5000)) && !tracker.looksAt(near(9000)))
    }

    @Test func whetherItIsInSightIsWritten() {
        var w = RideLog.Writer()
        let all = RideLog.read(w.write(.isInFront(false), at: 1) + w.write(.isInFront(true), at: 2)).compactMap { e in
            if case .isInFront(let on) = e.what { on } else { nil }
        }
        #expect(all == [false, true])
    }

    // MARK: Who may record, and what is kept

    /// Only who tests the app: never in the App Store's, and not where nobody can tell which one it is.
    @Test func onlyTestersCanRecord() {
        #expect(RideKeeping.isOffered(.debug) && RideKeeping.isOffered(.testFlight))
        #expect(!RideKeeping.isOffered(.appStore) && !RideKeeping.isOffered(.unknown))
    }

    @Test func itTurnsItselfOff() {
        func isOver(_ after: Double, left: Double? = nil, bytes: Int = 0) -> Bool {
            RideKeeping.isOver(began: 1000, leftAt: left.map { 1000 + $0 }, bytes: bytes, now: 1000 + after)
        }
        #expect(!isOver(60) && !isOver(3 * 3600) && isOver(4 * 3600))
        #expect(!isOver(1800, left: 1500) && isOver(2100, left: 1500))
        #expect(isOver(60, bytes: RideKeeping.mostBytes) && isOver(-3600))
    }

    @Test func theOldOnesGo() {
        let day = 86400.0, now = 100 * day
        func file(_ days: Double, _ mb: Int = 1) -> RideKeeping.File {
            .init(name: "\(days)", began: now - days * day, bytes: mb * 1_000_000)
        }
        #expect(RideKeeping.toDelete([file(0), file(6.9), file(7), file(30), file(-3)], now: now).map(\.name)
            .sorted() == [
                "-3.0",
                "30.0",
                "7.0"
            ])
        #expect(RideKeeping.toDelete([file(3, 30), file(1, 30), file(2, 30), file(4, 30)], now: now)
            .map(\.name) == ["4.0"])
    }

    // MARK: One's own

    @Test(.enabled(if: ProcessInfo.processInfo.environment["RIDE_LOG"] != nil)) func aRecordingGivenByHand() throws {
        let path = try #require(ProcessInfo.processInfo.environment["RIDE_LOG"])
        let all = RideLog.read(try Data(contentsOf: URL(filePath: path)))
        let began = all.first?.t ?? 0
        var last: RideLog.Said?
        print("LOG \(all.count) lines, \(Int((all.last?.t ?? 0) - began)) s")
        Self.replay(all) { t, then, now in
            defer { last = now }
            guard last?.isOther(than: now) != false || then.id != now.id else { return }
            func said(_ s: RideLog.Said) -> String {
                "\(s.id ?? "none \(s.out ?? "")") at \(Int(s.middle ?? 0)) m, \(Int((s.speed ?? 0) * 3.6)) km/h, seen \(s.isSeen), sure \(s.isSure), doubt \(Int(10 * (s.doubt ?? 0))), rival \(s.rival ?? "-")"
            }
            print("LOG \(Int(t - began)) s | then \(said(then)) | now \(said(now))")
        }
    }
}
