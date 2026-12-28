// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Rides drawn at random (`OwnRides`), and how well the tracker does on them. A few are replayed each time; several hundred by hand, with the numbers from … to … (docs/live.md):
/// `OWN_RIDES=1-400 apps/ios/scripts/test-logic.sh --filter OwnRidesTests`. What is tuned is tuned on 1 to 6000; the table in the docs is of others.
/// With `OWN_NONE=1` all of them are on the road beside it.
struct OwnRidesTests {
    /// What became of a ride.
    struct Score: Sendable {
        var seed = 0, words = ""
        var hasJourney = false, isRide = false
        /// Seconds after which it was found, counted from when it goes, or the app is opened.
        var after: Double?
        var right = 0.0, without = 0.0, drops = 0, droppedAt: [String] = []
        /// Seconds they sat in it with fixes, and how far it went in them.
        var aboard = 0.0, metres = 0.0
        /// Seconds in one they do not sit in.
        var wrong = 0.0, wrongID = "", wrongAt = 0
        /// Seconds until they were let go after they had got off and it was clear that they had.
        var letGo: [Double] = []
        /// Metres between where they are drawn and where they are; the times of the next stop, by how many seconds they are too late.
        var off: [Double] = [], times: [Double] = [], blindTimes: [Double] = []
        /// The same by what the engine says; and seconds in which times went into the journey though they are not in its vehicle.
        var engine: [Double] = [], written = 0.0
        /// Seconds in which they were shown in the vehicle they were in, and in which its times were given then.
        var known = 0.0, said = 0.0
        var isBad: Bool { drops > 0 || written > 20 || wrong > 5 || letGo.contains { $0 > 90 } }
    }

    static func replay(_ w: OwnRides, says: Bool = false) -> Score {
        var out = Score(
            seed: w.seed,
            words: w.words.joined(separator: ", "),
            hasJourney: w.hasJourney,
            isRide: w.own != nil
        )
        var tracker = OwnTracker(), clock = OwnClock(), dice = Dice(w.seed), t = w.opens, told = -Double.infinity,
            ahead = 0.0, next = 0, plan = -1, planned: Double?, was: String?, wasTruth: String?, before: OwnRides.Real?,
            apart: Double?, heard = -Double.infinity, shown: OwnRide.Now?, step = 0
        func log(_ s: String) {
            if says { print("DBG \(Int(t - 100_000)) \(s)") }
        }
        while t < w.end {
            if says, step % 20 == 0 { log(tracker.debugSaid) }
            t += 0.25
            step += 1
            // What the engine says.
            if t - told > 15 {
                told = t
                ahead = w.jumps * dice.share()
                if !w.isBlind, !w.hasJourney || tracker.isLooking { tracker.know(
                    w.told.compactMap { v in v.id == w.plans.last { $0.t <= t }?.id ? nil : v.near(t + ahead) },
                    at: t + ahead
                ) }
            }
            if let k = w.plans.lastIndex(where: { $0.t <= t }), let p = w.told.first(where: { $0.id == w.plans[k].id }),
               case let since = p.says.last(where: { $0.from <= t })?.from, k != plan || since != planned
            {
                (plan, planned) = (k, since)
                tracker.plan(.init(
                    id: p.id,
                    hops: p.hops(t),
                    length: p.length,
                    isLive: p.isLive,
                    isSure: w.plans[k].isSure,
                    to: w.plans[k].to
                ))
            }
            let now = clock.now(t + ahead, device: t)
            while next < w.fixes.count,
                  w.fixes[next]
                      .comes <=
                      t { var f = w.fixes[next].fix; f.time += (now - t) * 1000; tracker.take(f); next += 1; heard = t }
            shown = tracker.show(at: now)
            let id = tracker.ride?.id, real = w.truth(t)
            // Whether that is right.
            func same(_ id: String?,
                      _ r: OwnRides.Real?) -> Bool
            {
                id == r?.id || r?.id == "own" && id != nil && id == w.twin?.id && t < w
                    .twin!.until
            }
            // A time that is still to come goes into the journey.
            func writes(_ now: Double) -> Bool {
                tracker.times(at: now).contains { $0.arr > now }
            }
            if real?.id != wasTruth {
                log("-- they are in \(real?.id ?? "none")")
                if let b = before, same(was, b) { apart = .infinity } else { apart = nil; before = nil }
                wasTruth = real?.id
            }
            if id != was { log("shown \(was ?? "none") -> \(id ?? "none \(tracker.out.map { "\($0)" } ?? "")")") }
            defer { was = id }
            if let b = before, let since = apart, b.id != real?.id {
                if since == .infinity {
                    let p = w.place(t).at, n = Int(b.length / 10)
                    if (-n ... n).allSatisfy({ LiveGeo.distM(
                        b.place(t, seat: Double($0) * b.length / 2 / Double(n)).at,
                        p
                    ) > 50 }) { apart = t; log("clear of it") }
                }
                if id == b.id, id == tracker.plan?.id, apart! < t, writes(now) { out.written += 0.25 }
                // (without a signal nobody can know)
                if apart! < t, t - heard > 35 { apart! += 0.25 }
                if !same(id, b) { out.letGo.append(max(0, t - min(t, apart!))); (before, apart) = (nil, nil) }
                else if t >= w.end { if apart! < t { out.letGo.append(t - apart!) } }
            } else if let id,
                      !same(id, real)
            { out.wrong += 0.25; if id == tracker.plan?.id,
                                    writes(now) { out.written += 0.25 }; if out.wrongID.isEmpty
                { (
                    out.wrongID,
                    out.wrongAt
                ) = (id, Int(t - 100_000)) }
            }
            guard let real else { continue }
            if same(id, real) { before = real }
            let isIn = same(id, real)
            if isIn { out.known += 0.25; if writes(now) { out.said += 0.25 } }
            if real.id == "own" {
                if t - heard < 20 { out.aboard += 0.25; out.metres += real.place(t, seat: 0).speed / 4 }
                if isIn { out.right += 0.25; if out.after == nil { out.after = max(0, t - max(w.opens, real.dep[0])) }
                } else if out.after != nil { out.without += 0.25 }
            }
            if !isIn, was != nil, same(was, real),
               t < w
                   .end -
                   20
            {
                out.drops += 1; out.droppedAt.append("\(Int(t - 100_000)) \(id ?? tracker.out.map { "\($0)" } ?? "")")
            }
            guard isIn, let ride = tracker.ride, let shown, step % 8 == 0 else { continue }
            if let a = out.after, t - max(w.opens, real.dep[0]) - a > 20, let p = ride.way.point(
                at: shown.s + shown.seat,
                run: ride.way.run(at: shown.s)
            ) { out.off.append(LiveGeo.distM(p, w.place(t).at)) }
            // The time at the next stop, where nothing is still to come that nobody can know of.
            guard step % 40 == 0, !real.isTroubled(t), case let arr = real.arr,
                  let k = arr.firstIndex(where: { $0 > t + 1 }), k > 0,
                  let hops = w.told.first(where: { $0.id == ride.id })?.hops(t),
                  t >= real.dep[k - 1] || t < hops[k - 1].dep,
                  let x = tracker.times(at: now).first(where: { $0.seq == k }) else { continue }
            if says {
                log(
                    "ride at \(Int(shown.s)) real \(Int(real.legs[real.leg(t)].at(t))) seat \(Int(shown.seat)) late \(Int(ride.late ?? -999)) seen \(ride.isSeen(now)) next \(k) by \(Int(x.arr - (now - t) - arr[k]))"
                )
            }
            out.engine.append(hops[k - 1].arr - arr[k])
            if ride.isSeen(now) { out.times.append(x.arr - (now - t) - arr[k]) }
            else { out.blindTimes.append(x.arr - (now - t) - arr[k]) }
        }
        return out
    }

    static func ride(_ seed: Int) -> OwnRides {
        OwnRides(seed, isRider: ProcessInfo.processInfo.environment["OWN_NONE"].map { _ in false })
    }

    /// `from` … `to`, some at a time.
    static func all(_ seeds: ClosedRange<Int>) -> [Score] {
        let out = Box()
        DispatchQueue.concurrentPerform(iterations: seeds.count) { k in
            if ProcessInfo.processInfo
                .environment["OWN_TRACE"] !=
                nil { FileHandle.standardError.write("ride \(seeds.lowerBound + k)\n".data(using: .utf8)!) }
            out.add(replay(ride(seeds.lowerBound + k)))
        }
        return out.all.sorted { $0.seed < $1.seed }
    }
    final class Box: @unchecked Sendable {
        private let lock = NSLock(), box = Mine()
        private final class Mine { var all: [Score] = [] }
        func add(_ s: Score) {
            lock.withLock { box.all.append(s) }
        }
        var all: [Score] { lock.withLock { box.all } }
    }

    static func say(_ name: String, _ all: [Score]) {
        guard !all.isEmpty else { return }
        let rides = all.filter(\.isRide), took = rides.compactMap(\.after), off = all.flatMap(\.off),
            times = all.flatMap(\.times), blind = all.flatMap(\.blindTimes), go = all.flatMap(\.letGo)
        func most(_ x: [Double], _ s: Double) -> String {
            x.isEmpty ? "-" : String(
                format: "%.1f %%",
                100 * Double(x.filter { abs($0) <= s }.count) / Double(x.count)
            )
        }
        print(
            "OWN | \(name) | \(all.count) | \(rides.filter { $0.after == nil }.count) | \(whole(OwnRidesTests.share(took, 0.5))) / \(whole(OwnRidesTests.share(took, 0.9))) s | \(rides.filter { $0.drops > 0 }.count) | \(all.filter { $0.wrong > 5 }.count) | \(go.filter { $0 > 90 }.count) of \(go.count), \(whole(OwnRidesTests.share(go, 0.5))) / \(whole(OwnRidesTests.share(go, 0.95))) s | \(whole(OwnRidesTests.share(off, 0.5))) / \(whole(OwnRidesTests.share(off, 0.95))) m | \(most(times, 30)), \(most(blind, 30)), engine \(most(all.flatMap(\.engine), 30)) | \(all.filter { $0.written > 0 }.count), \(Int(all.map(\.written).max() ?? 0)) s; and in it \(whole(100 * all.map(\.said).reduce(0, +) / max(1, all.map(\.known).reduce(0, +)))) % of the time |"
        )
    }
    private static func share(_ x: [Double], _ p: Double) -> Double {
        x.isEmpty ? .nan : x.sorted()[min(
            x.count - 1,
            Int(Double(x.count) * p)
        )]
    }

    static func table(_ all: [Score]) {
        print(
            "OWN | | rides | never found | found after, half / 90 % | dropped | in a wrong one | let go after more than 90 s; half / 95 % | off, half / 95 % | time of the next stop within 30 s, seen / not seen, and by the engine | times written though they are not in it: rides, longest |"
        )
        for (name, isIn) in [
            ("With a journey", { $0.hasJourney }),
            ("Without one", { !$0.hasJourney && $0.isRide }),
            ("In none", { !$0.isRide })
        ] as [(String, (Score) -> Bool)] { say(name, all.filter(isIn)) }
        for mode in ["rail", "tram", "bus", "boat"] { say(mode, all.filter { $0.words.hasPrefix(mode) }) }
        for word in [
            "good fixes",
            "middling fixes",
            "rough fixes",
            "few",
            "gaps",
            "turns",
            "thought",
            "coupled",
            "held",
            "changes",
            "gets off"
        ] { say(word, all.filter { $0.words.contains(word) }) }
        say("All", all)
    }

    /// Whatever comes in, in whatever order: ways that change, plans that come and go, fixes from anywhere and of another time. It need not be right, but it goes on.
    @Test func nothingBreaksIt() {
        let many = ProcessInfo.processInfo.environment["OWN_BREAKS"].flatMap(Int.init) ?? 40
        DispatchQueue.concurrentPerform(iterations: many) { k in
            var d = Dice(90_000 + k), tracker = OwnTracker(), clock = OwnClock()
            let w = OwnRides(k + 1), some = w.told.flatMap { v in v.says.flatMap(\.hops) }
            var t = w.opens
            for (n, f) in w.fixes.enumerated() {
                var f = f.fix
                t = f.time / 1000
                if d.is(0.02) { f.coordinate = LiveGeo.offset(f.coordinate, east: d.bell(3000), north: d.bell(3000)) }
                if d.is(0.01) { f.time += d.bell(400) * 1000 }
                if d.is(0.02) { f.accuracy = d.within(0, 90) }
                if d.is(0.05) { f.speed = d.is(0.5) ? nil : d.within(0, 60) }
                if d.is(0.03) { f.course = d.is(0.5) ? nil : d.within(0, 360) }
                if n % 12 == 0 {
                    tracker.know(w.told.compactMap { v in
                        guard d.is(0.8), var x = v.near(t + (d.is(0.1) ? d.bell(500) : 0)) else { return nil }
                        if d.is(0.05), let other = some.randomElement(using: &d) { x.hop = other }
                        if d.is(0.05) { x.hop.nextSeq += d.whole(-2, 2) }
                        if d.is(0.05) { x.hop.arr += d.bell(300) }
                        if d.is(0.05) { x.hop.behind = nil }
                        if d.is(0.05) { x.hop.onward = nil }
                        return x
                    }, at: t)
                }
                if d.is(0.01) {
                    let v = w.told[d.whole(0, w.told.count - 1)], hops = v.hops(t), from = d.whole(0, hops.count - 1)
                    tracker.plan(d.is(0.3) ? nil : .init(
                        id: v.id,
                        hops: d.is(0.05) ? [] : Array(hops[from...]),
                        length: d.within(5, 400),
                        follows: d.is(0.3) ? tracker.ride?.id : nil,
                        isSure: d.is(0.5),
                        to: d.is(0.5) ? d.whole(0, 9) : nil
                    ))
                }
                tracker.take(f)
                let now = clock.now(t + d.within(0, 2), device: t)
                if let x = tracker.show(at: now + (d.is(0.01) ? d.within(0, 3000) : 0)), let r = tracker.ride {
                    if !x.s.isFinite || !x.seat.isFinite || r.way.hop(at: x.s) == nil || r.way
                        .point(at: x.s + x.seat) == nil { Issue.record("ride \(k + 1) is nowhere") }
                    if r.times(at: now)
                        .contains(where: { !$0.arr.isFinite || $0.dep?.isFinite == false })
                    {
                        Issue.record("ride \(k + 1) has no time")
                    }
                }
            }
        }
    }

    /// A gap in the fixes after which the run was over that it was looked for on: the app crashed there.
    @Test func aGapBeyondTheEndOfItsRun() {
        #expect(Self.replay(OwnRides(399)).drops == 0)
    }

    /// They sit in the train of their journey, which is late and drawn a little aside, and another one goes along right beside it: they stay in theirs.
    @Test func theOneBesideDoesNotTakeThemOutOfTheirs() {
        #expect(Self.replay(OwnRides(4207)).wrong <= 5)
    }

    /// They got off, and the train goes on past them, or they go a little along its line: they are not in it again.
    @Test(arguments: [4191, 4618, 5845]) func whoGotOffIsNotPutBack(seed: Int) {
        #expect(Self.replay(OwnRides(seed)).wrong <= 5)
    }

    /// The first ones, each time: what is worse than this has become worse.
    @Test func someOfThem() {
        let all = Self.all(1 ... 60), rides = all.filter(\.isRide)
        Self.say("1 to 60", all)
        #expect(rides.filter { $0.drops > 0 }.count <= 1)
        #expect(all.filter { $0.wrong > 5 }.count <= 2)
        #expect(rides.filter { $0.after == nil }.count <= 10)
        #expect(all.filter { $0.letGo.contains { $0 > 90 } }.count <= 4)
        #expect(all.allSatisfy { $0.written < 60 })
        let times = all.flatMap(\.times)
        #expect(Double(times.filter { abs($0) <= 30 }.count) > 0.85 * Double(times.count))
    }

    @Test func manyOfThem() {
        let env = ProcessInfo.processInfo.environment
        if let some = env["OWN_RIDE"]?.split(separator: ",")
            .compactMap({ Int($0) })
        {
            for n in some {
                let w =
                    Self.ride(n); print("DBG ---- \(n) \(w.words.joined(separator: ", "))"); print(
                        "DBG told \(w.told.map { v in "\(v.id) \(v.hops(0).map { "\($0.nextSeq):\(Int($0.dep) % 100_000)-\(Int($0.arr) % 100_000)" })" })"
                    ); _ =
                    Self.replay(
                        w,
                        says: true
                    )
            }; return
        }
        guard let r = env["OWN_RIDES"]?.split(separator: "-").compactMap({ Int($0) }), r.count == 2 else { return }
        let all = Self.all(r[0] ... r[1])
        Self.table(all)
        for s in all
            where s
            .isBad
        {
            print(
                "BAD \(s.seed) \(s.hasJourney ? "J" : "-") drops \(s.droppedAt) without \(Int(s.without)) wrong \(Int(s.wrong)) \(s.wrongID) at \(s.wrongAt) go \(s.letGo.map { Int($0) }) written \(Int(s.written)) | \(s.words)"
            )
        }
        for s in all
            where s.isRide && s.after == nil
        { print(
            "LOST \(s.seed) \(s.hasJourney ? "J" : "-") \(Int(s.aboard)) s \(Int(s.metres)) m | \(s.words)"
        ) }
        for s in all {
            let n = s.times.filter { abs($0) > 30 }
                .count; if n >
                5
            {
                print(
                    "TIME \(s.seed) \(s.hasJourney ? "J" : "-") \(n) of \(s.times.count), worst \(Int(s.times.max { abs($0) < abs($1) }!)) | \(s.words)"
                )
            }
        }
    }
}
