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
                for s in asked.stands { map.take(s.id, s.stop, s.at) }
                tracker.take(
                    f,
                    stands: { id, _, _, stop in map.at(id, stop) },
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
            // (trains halt some metres before the middle or after it, and the map has them where the engine does)
            var asked = RideLog.Asked()
            tracker.take(
                f.fix,
                stands: { id, _, length, stop in
                    let at = stop + 0.3 * length * sin(stop + Double(id.count))
                    asked.stands.append((id, stop, at))
                    return at
                },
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
        let line = LiveLine([.init(latitude: 47, longitude: 8), .init(latitude: 47.05, longitude: 8.01)])
        let motion = HopMotion(accel: 0.6, brake: 0.6, cruise: 30, lenM: 5600)
        var way = HopWayData(start: 0.1, end: 0.9, motion: motion)
        way.motion?.run = TrainRun(motion, seconds: 260, known: nil)
        let p = EncodedPath("abc", side: TrackSide(from: .init(line.points[0]), right: 2), laid: line)
        way.path = p
        way.beyond = .init(start: p, end: p, before: nil, after: 35.5)
        let hop = VehicleHop(
            from: line.points[0],
            to: line.points[1],
            dep: 0,
            arr: 260,
            nextSeq: 1,
            way: way,
            mode: .rail
        )
        var w = RideLog.Writer()
        guard case .know(let all)? = RideLog.read(w.write(.know([.init(id: "a", hop: hop, length: 200)]), at: 0)).first?
            .what
        else { return #expect(Bool(false)) }
        let back = try #require(all.first?.hop.way)
        #expect(way.motion?.run != nil && back.motion == way.motion && back.path == way.path && back.path?.side == p
            .side)
        #expect(back.beyond == way.beyond && back.start == 0.1 && back.end == 0.9)
        #expect(abs((back.path?.line.lengthKm ?? 0) - line.lengthKm) < 1e-5)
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
