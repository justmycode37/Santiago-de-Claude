// LOGIC_TEST
import CoreLocation
import Foundation
import Testing
@testable import Santiago

/// Off the vehicle below ground, where no fix or only rough ones say so: by the steps the phone counts, and only at the stop where they want to get off.
struct OwnStepsTests {
    enum Fixes: CaseIterable, Sendable { case none, rough }

    /// - Parameters:
    ///   - walks: from when until when they walk (s from the arrival at their stop)
    /// - Returns: when they were out of it (s from that arrival)
    private func out(_ fixes: Fixes, walks: ClosedRange<Double>, seed: Int, until: Double = 120) -> Double? {
        var d = Dice(70_000 + seed)
        let line = RideLine.bends(9000), real = RealRide(
            line,
            stops: [300, 2600, 5200, 7600],
            from: 100_000,
            cruise: 20,
            dwell: 60
        ), hops = real.hops(&d, off: 3)
        var tracker = OwnTracker(), t = real.dep[0] - 30, steps = 0.0, told = 0.0
        tracker.plan(.init(id: "own", hops: hops, length: 150, isSure: true, from: 0, to: hops[1].nextSeq))
        let there = real.arr[2], dark = there - 25
        while t < there + until {
            t += 1
            let isWalking = walks.contains(t - there), acc = t < dark ? 8.0 : 40 + 20 * d.share()
            if t < dark || fixes == .rough, Int(t) % (t < dark ? 1 : 4) == 0 {
                let p = line.at(real.at(min(t, there + 20)))
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(p, east: d.bell(0.4 * acc), north: d.bell(0.4 * acc)),
                    accuracy: acc,
                    time: t * 1000,
                    speed: t < dark ? real.speed(t) : nil,
                    course: t < dark ? line.course(real.at(t)) : nil
                ))
            }
            if isWalking { steps += 1.8 }
            if t - told >= 3, steps > 0 { told = t; tracker.step(Int(steps), at: t) }
            _ = tracker.show(at: t)
            if t > there - 60, tracker.ride == nil { return t - there }
        }
        return nil
    }

    @Test(arguments: Fixes.allCases) func whoWalksOffIsOut(_ fixes: Fixes) {
        let all = (1 ... 20).map { out(fixes, walks: 8 ... 200, seed: $0) }, took = all.compactMap(\.self)
        print(
            "OWN OFF \(fixes): out \(took.count) of \(all.count), \(whole(share(took, 0.5))) / \(whole(took.max() ?? .nan)) s after the arrival"
        )
        #expect(took.count == all.count)
        #expect(took.allSatisfy { $0 > 5 && $0 < 60 }, "\(took.map { whole($0) })")
    }

    /// To the door before it halts, or through the coach on the way: they are still in it.
    @Test(arguments: Fixes.allCases) func whoWalksInItIsNot(_ fixes: Fixes) {
        for seed in 1 ... 20 {
            #expect(out(fixes, walks: -300 ... -2, seed: seed, until: 6) == nil)
        }
    }

    /// Everything ends at their stop, the line or what is known of it; and the phone tells of the steps only once, some seconds after they were made.
    @Test(arguments: [true, false], [true, false]) func offAtTheLastStop(isLast: Bool, isOnce: Bool) {
        for seed in 1 ... 10 {
            var d = Dice(70_500 + seed)
            let line = RideLine.bends(9000), real = RealRide(
                line,
                stops: isLast ? [300, 2600, 5200] : [300, 2600, 5200, 7600],
                from: 100_000,
                cruise: 20,
                dwell: 90
            ), hops = real.hops(&d, off: 3)
            var tracker = OwnTracker(), t = real.dep[0] - 30, out: Double?
            tracker.plan(.init(id: "own", hops: hops, length: 150, isSure: true, from: 0, to: hops[1].nextSeq))
            let there = real.arr[2]
            tracker.step(0, at: there - 200)
            while t < there + 80, out == nil {
                t += 1
                if t < there - 40 {
                    tracker.take(LiveFix(
                        coordinate: line.at(real.at(t)),
                        accuracy: 8,
                        time: t * 1000,
                        speed: real.speed(t),
                        course: line.course(real.at(t))
                    ))
                }
                let made = max(0, t - there - 10) * 1.8
                if isOnce ? Int(t - there) == 32 : made > 0 && Int(t) % 3 == 0 { tracker.step(Int(made), at: t) }
                _ = tracker.show(at: t)
                if t > there - 30, tracker.ride == nil { out = t - there }
            }
            #expect(out.map { $0 > 10 && $0 < 45 } == true, "seed \(seed): \(out ?? -1)")
            #expect(tracker.gotOff?.seq == hops[1].nextSeq)
            // the same journey again: they are not off it before it has begun
            let plan = tracker.plan
            tracker.plan(nil)
            tracker.plan(plan)
            #expect(tracker.gotOff == nil)
        }
    }

    /// Minutes before their stop the last fix comes: by its times alone the vehicle comes near, and then the steps are to be heard.
    @Test func theStepsAreHeardInTime() {
        var d = Dice(70_900)
        let line = RideLine.bends(12000), real = RealRide(line, stops: [300, 2600, 11000], from: 100_000, cruise: 20),
            hops = real.hops(&d, off: 3)
        var tracker = OwnTracker(), t = real.dep[0] - 30
        tracker.plan(.init(id: "own", hops: hops, length: 150, isSure: true, from: 0, to: hops[1].nextSeq))
        while t < real.arr[2] - 240 {
            t += 1
            tracker.take(LiveFix(
                coordinate: line.at(real.at(t)),
                accuracy: 8,
                time: t * 1000,
                speed: real.speed(t),
                course: line.course(real.at(t))
            ))
        }
        #expect(tracker.ride != nil && !tracker.isNearExit(at: t))
        while t < real.arr[2] - 60 { t += 1; _ = tracker.show(at: t) }
        #expect(tracker.isNearExit(at: t))
    }

    /// The tram is held at the lights 70 m before their stop, for a while: it is not there. Nobody is let go there who walks to the door, or as it creeps on; and at the stop it is known at once.
    @Test func theLightsBeforeTheStopAreNotTheStop() {
        for seed in 1 ... 40 {
            var d = Dice(71_500 + seed)
            let line = RideLine.bends(3000), real = RealRide(
                line,
                stops: [200, 700, 1300, 2000],
                from: 100_000,
                cruise: 12,
                dwell: 40,
                halts: [(1230, 35)]
            ), hops = real.hops(&d, off: 3, beside: 3, mode: .tram), seat = 30 * (d.share() - 0.5)
            var tracker = OwnTracker(), t = real.dep[0] - 30, off = (east: 0.0, north: 0.0), first: Double?,
                wasOut = false
            tracker.plan(.init(id: "own", hops: hops, length: 36, isSure: true, from: 0, to: hops[1].nextSeq))
            let there = real.arr[2]
            tracker.step(0, at: t)
            while t < there + 12 {
                t += 1
                let at = real.at(t) + seat
                off = (0.9 * off.east + d.bell(1), 0.9 * off.north + d.bell(1))
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(at), east: off.east, north: off.north),
                    accuracy: 6,
                    time: t * 1000,
                    speed: real.speed(t),
                    course: real.speed(t) > 0.5 ? line.course(at) : nil
                ))
                // (twelve steps, at the lights)
                if t > there - 35, t < there - 25 { tracker.step(Int(1.8 * (t - there + 35)), at: t) }
                _ = tracker.show(at: t)
                if t > there - 60, tracker.ride == nil { wasOut = true }
                if t > there - 60, first == nil, tracker.ride?.isAt?.seq == hops[1].nextSeq { first = t - there }
            }
            #expect(!wasOut, "seed \(seed)")
            #expect(first.map { $0 > -4 && $0 < 9 } == true, "seed \(seed): \(first ?? -999)")
        }
    }

    /// Where a train is held before their stop: some hundred metres before the platform, just before it, or with its front along it already.
    enum Signal: CaseIterable, Sendable { case far, near, inside }

    /// A train waits at signals as well, and for longer. Its platform is a little longer than the train; they have sat in it since the stop before, somewhere in it, and go to the door while it is held. They are let go once it stands at the platform, and not before.
    @Test(arguments: Signal.allCases, [100.0, 200, 400]) func aTrainAtASignalIsNotThere(
        _ signal: Signal,
        length: Double
    ) {
        var early = 0, late = 0, sure = 0, known = 0
        for seed in 1 ... 24 {
            var d = Dice(71_800 + seed)
            let before = switch signal {
            case .far: 250 + 350 * d.share()
            case .near: 60 + 90 * d.share()
            case .inside: -40.0
            }
            let stops = [300.0, 4000, 8500, 13000], line = RideLine.bends(14000),
                held = stops[2] - length - 10 - before, wait = 30 + 90 * d.share()
            let real = RealRide(
                line, stops: stops, from: 100_000, cruise: 30, dwell: 90, halts: [(held, wait)]
            ), hops = real.hops(&d, off: 10, beside: 5), seat = 0.8 * length * (d.share() - 0.5)
            var tracker = OwnTracker(), t = real.dep[0] - 30, off = (east: 0.0, north: 0.0), steps = 0.0, out: Double?,
                isSure = false, isKnown = false
            tracker.plan(.init(id: "own", hops: hops, length: length, isSure: true, from: 0, to: hops[1].nextSeq))
            let there = real.arr[2]
            tracker.step(0, at: t)
            while t < there + 80, out == nil {
                t += 1
                // (from ten seconds after it stands at the platform on they walk along that)
                let walked = max(0, t - there - 10) * 1.3, at = real.at(min(t, there + 60)) + seat + walked,
                    v = walked > 0 ? 1.3 : real.speed(t)
                off = (0.9 * off.east + d.bell(1), 0.9 * off.north + d.bell(1))
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(at), east: off.east, north: off.north),
                    accuracy: 6, time: t * 1000, speed: v, course: v > 0.5 ? line.course(at) : nil
                ))
                // (twelve steps while it is held)
                if real.speed(t) == 0, abs(real.at(t) - held) < 1, steps < 12 { steps += 1.8 }
                if walked > 0 { steps += 1.8 }
                tracker.step(Int(steps), at: t)
                _ = tracker.show(at: t)
                if t > there - 300, t < there - 1, tracker.ride?.isSurelyAt?.seq == hops[1].nextSeq { isSure = true }
                if t > there, tracker.ride?.isSurelyAt?.seq == hops[1].nextSeq { isKnown = true }
                if t > there - 300, tracker.ride == nil { out = t - there }
            }
            if let out, out < 0 { early += 1 }
            if out.map({ $0 > 60 }) ?? true { late += 1 }
            if isSure { sure += 1 }
            if isKnown { known += 1 }
        }
        print(
            "OWN SIGNAL \(signal) \(whole(length)) m: let go before the stop \(early), late \(late), taken for there \(sure), known at the platform \(known), of 24"
        )
        #expect(early == 0)
        #expect(late == 0)
        #expect(sure == 0)
        #expect(known >= 16)
    }

    /// Four or five minutes at a signal with its front along the platform, and the last stop anybody knows of: they stay in it. Neither the station nor the clock lets them go, it is not said to have come, and no notice comes long before.
    @Test func aLongWaitAtASignalIsNotGettingOff() {
        for seed in 1 ... 20 {
            var d = Dice(71_850 + seed)
            let line = RideLine.bends(10000), wait = 180 + 120 * d.share(), real = RealRide(
                line, stops: [300, 4000, 8500], from: 100_000, cruise: 30, dwell: 90, halts: [(8430, wait)]
            ), hops = real.hops(&d, off: 3, beside: 3), there = real.arr[2]
            var tracker = OwnTracker(), t = real.dep[0] - 30, isHeard = false, held: Double?
            tracker.plan(.init(id: "own", hops: hops, length: 100, isSure: true, from: 0, to: hops[1].nextSeq))
            while t < there + 5 {
                t += 1
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(real.at(t)), east: d.bell(1), north: d.bell(1)),
                    accuracy: 6, time: t * 1000, speed: real.speed(t),
                    course: real.speed(t) > 0.5 ? line.course(real.at(t)) : nil
                ))
                _ = tracker.show(at: t)
                if t > real.dep[0] + 60 { #expect(tracker.ride != nil, "seed \(seed): \(Int(t - there))") }
                guard real.speed(t) == 0, abs(real.at(t) - 8430) < 1 else { held = nil; continue }
                // (after some seconds it is known to stand)
                held = held ?? t
                guard t - held! > 8 else { continue }
                // (twelve steps to the door, as the station's sensors count them)
                isHeard = isHeard || tracker.walks(at: t, steps: 1000 + min(12, Int(t - there + wait)))
                for x in tracker.times(at: t) where x.seq == hops[1].nextSeq { #expect(x.arr > t + 10, "seed \(seed)") }
                if t < there - 45 { #expect(tracker.stands(at: t) == nil, "seed \(seed): \(Int(t - there))") }
            }
            #expect(!isHeard, "seed \(seed)")
            #expect(tracker.gotOff == nil, "seed \(seed)")
        }
    }

    /// In the rear of a train of 300 m, 120 m behind its middle, and nobody knows that yet: "Get off now" comes as it stands.
    @Test(arguments: [0.0, 1]) func theRearOfALongTrainIsTold(before: Double) {
        for seed in 1 ... 20 {
            var d = Dice(71_880 + seed)
            let stops = before == 0 ? [300.0, 5000] : [300, 4000, 9000], line = RideLine.bends(10000),
                real = RealRide(line, stops: stops, from: 100_000, cruise: 30, dwell: 60),
                hops = real.hops(&d, off: 3, beside: 3), there = real.arr.last!
            var tracker = OwnTracker(), t = real.dep[0] + 40, first: Double?
            tracker.plan(.init(id: "own", hops: hops, length: 300, isSure: true, from: 0, to: hops.last!.nextSeq))
            while t < there + 40 {
                t += 1
                let at = real.at(t) - 120
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(max(0, at)), east: d.bell(2), north: d.bell(2)),
                    accuracy: 8, time: t * 1000, speed: real.speed(t), course: line.course(max(0, at))
                ))
                _ = tracker.show(at: t)
                if first == nil, tracker.stands(at: t)?.seq == hops.last!.nextSeq { first = t - there }
            }
            #expect(first.map { $0 > -12 && $0 < 12 } == true, "seed \(seed): \(first ?? -999)")
        }
    }

    /// Two minutes at the pace of somebody on foot, in a jam: they are still in it, and have not got off early.
    @Test func whoCreepsAlongIsStillInIt() {
        for seed in 1 ... 20 {
            var d = Dice(71_890 + seed)
            let line = RideLine.bends(5000), real = RealRide(
                line, stops: [200, 1500, 4000], from: 100_000, cruise: 12, slower: [(2000, 2180, 1.5)]
            ), hops = real.hops(&d, off: 3, beside: 3, mode: .tram)
            var tracker = OwnTracker(), t = real.dep[0] - 30
            tracker.plan(.init(id: "own", hops: hops, length: 36, isSure: true, from: 0, to: hops[1].nextSeq))
            while t < real.arr[2] - 5 {
                t += 1
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(real.at(t)), east: d.bell(2), north: d.bell(2)),
                    accuracy: 8, time: t * 1000, speed: real.speed(t),
                    course: real.speed(t) > 0.5 ? line.course(real.at(t)) : nil
                ))
                _ = tracker.show(at: t)
                if t > real.dep[0] + 40 { #expect(tracker.ride?.id == "own", "seed \(seed): \(Int(t - real.arr[2]))") }
            }
            #expect(tracker.gotOffEarly == nil, "seed \(seed)")
        }
    }

    /// Held at a signal before their stop for minutes after it was expected there, further off than any halt explains: nobody tells them to get off, and nobody lets them off, before it is at the platform.
    @Test func pastItsTimeAtASignalIsNotThereEither() {
        for seed in 1 ... 20 {
            var d = Dice(71_910 + seed)
            let line = RideLine.bends(10000), real = RealRide(
                line, stops: [300, 4000, 8500], from: 100_000, cruise: 30, dwell: 60, halts: [(8360, 240)]
            ), there = real.arr[2]
            var hops = real.hops(&d, off: 3, beside: 3)
            hops[1].arr = there - 240
            var tracker = OwnTracker(), t = real.dep[0] - 30, told: Double?, out: Double?
            tracker.plan(.init(id: "own", hops: hops, length: 200, isSure: true, from: 0, to: hops[1].nextSeq))
            while t < there + 120, out == nil {
                t += 1
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(real.at(t)), east: d.bell(1), north: d.bell(1)),
                    accuracy: 6, time: t * 1000, speed: real.speed(t),
                    course: real.speed(t) > 0.5 ? line.course(real.at(t)) : nil
                ))
                _ = tracker.show(at: t)
                if told == nil, tracker.stands(at: t)?.seq == hops[1].nextSeq { told = t - there }
                if t > real.dep[0] + 60, tracker.ride == nil { out = t - there }
            }
            #expect(told.map { $0 > -12 && $0 < 12 } == true, "told, seed \(seed): \(told ?? -999)")
            #expect(out.map { $0 > 0 } == true, "let go, seed \(seed): \(out ?? -999)")
        }
    }

    /// No signal any more while it stands at a stop, and it goes on below ground: when it is at the next one is said as before, and does not move away with the clock.
    @Test func theTimesGoOnWhereTheSignalWasLostAtAStop() {
        for seed in 1 ... 20 {
            var d = Dice(71_930 + seed)
            let line = RideLine.bends(10000), real = RealRide(
                line, stops: [300, 4000, 8500], from: 100_000, cruise: 30, dwell: 40
            ), hops = real.hops(&d, off: 2, beside: 3)
            var tracker = OwnTracker(), t = real.dep[0] - 30, worst = 0.0
            tracker.plan(.init(id: "own", hops: hops, length: 100, isSure: true, from: 0, to: hops[1].nextSeq))
            while t < real.arr[2] - 5 {
                t += 1
                if t < real.arr[1] + 25 { tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(real.at(t)), east: d.bell(1), north: d.bell(1)),
                    accuracy: 6, time: t * 1000, speed: real.speed(t),
                    course: real.speed(t) > 0.5 ? line.course(real.at(t)) : nil
                )) }
                _ = tracker.show(at: t)
                guard t > real.dep[1] + 40, let x = tracker.times(at: t).first(where: { $0.seq == hops[1].nextSeq })
                else { continue }
                worst = max(worst, abs(x.arr - real.arr[2]))
            }
            #expect(worst > 0 && worst < 25, "seed \(seed): \(worst)")
        }
    }

    /// The signal is lost at a platform where nobody can tell yet whether it is held before it, and by the fixes its middle is past the stop's point: it stands there until it leaves.
    @Test func itStaysAtThePlatformWithoutASignal() {
        for seed in 1 ... 20 {
            var d = Dice(71_950 + seed)
            let line = RideLine.bends(10000), real = RealRide(
                line, stops: [300, 4000, 8500], from: 100_000, cruise: 30, dwell: 120
            ), hops = real.hops(&d, off: 2, beside: 1), stop = 4000.0
            var tracker = OwnTracker(), t = real.dep[0] + 40, on: [Double] = []
            tracker.plan(.init(id: "own", hops: hops, length: 300, isSure: true, from: 0, to: hops[1].nextSeq))
            while t < real.dep[1] - 10 {
                t += 1
                // (they sit in its front)
                let at = real.at(t) + 110
                if t < real.arr[1] + 15 { tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(at), east: d.bell(1), north: d.bell(1)),
                    accuracy: 6, time: t * 1000, speed: real.speed(t),
                    course: real.speed(t) > 0.5 ? line.course(at) : nil
                )) }
                let s = tracker.show(at: t)?.s
                if t > real.arr[1] + 14, let s { on.append(s) }
            }
            let goes = (on.max() ?? 999) - (on.first ?? 0)
            #expect(goes < 40, "seed \(seed): \(goes) m, from \((on.first ?? 0) - stop)")
        }
    }

    /// Taken out of their own tram in a jam, wrongly, and it is minutes later after that than anybody knows: from its next stop on they are in it again.
    @Test func aWrongGoodbyeInAJamDoesNotLast() {
        for seed in 1 ... 20 {
            var d = Dice(71_970 + seed)
            let line = RideLine.bends(8000), real = RealRide(
                line, stops: [200, 1500, 3000, 7000], from: 100_000, cruise: 12, slower: [(2000, 2300, 1.5)]
            )
            var hops = real.hops(&d, off: 3, beside: 3, mode: .tram)
            hops[1].arr -= 175
            (hops[2].dep, hops[2].arr) = (hops[2].dep - 175, hops[2].arr - 175)
            var tracker = OwnTracker(), t = real.dep[0] - 30, isOut = false, back: Double?
            tracker.plan(.init(id: "own", hops: hops, length: 36, isSure: true, from: 0, to: hops[2].nextSeq))
            while t < real.arr[3] - 5 {
                t += 1
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(real.at(t)), east: d.bell(2), north: d.bell(2)),
                    accuracy: 8, time: t * 1000, speed: real.speed(t),
                    course: real.speed(t) > 0.5 ? line.course(real.at(t)) : nil
                ))
                _ = tracker.show(at: t)
                if !isOut, real.at(t) > 2030 { isOut = true; tracker.leave(t, .beside) }
                if isOut, back == nil, real.at(t) > 2300, tracker.ride?.id == "own" { back = real.at(t) - 3000 }
            }
            #expect(back.map { $0 < 900 } == true, "seed \(seed): \(back ?? -1) m")
        }
    }

    /// In the last coach of a long train: where that stands, 130 m behind its middle, is no light before the station.
    @Test func theLastCoachIsAtTheStopToo() {
        for seed in 1 ... 20 {
            var d = Dice(71_700 + seed)
            let line = RideLine.bends(9000), real = RealRide(
                line,
                stops: [300, 4000, 8000],
                from: 100_000,
                cruise: 25,
                dwell: 60
            ), hops = real.hops(&d, off: 3)
            var tracker = OwnTracker(), t = real.dep[0] + 40, first: Double?
            tracker.plan(.init(id: "own", hops: hops, length: 300, isSure: true, from: 0, to: hops[0].nextSeq))
            while t < real.arr[1] + 20 {
                t += 1
                let at = real.at(t) - 130
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(at), east: d.bell(3), north: d.bell(3)),
                    accuracy: 8,
                    time: t * 1000,
                    speed: real.speed(t),
                    course: line.course(at)
                ))
                _ = tracker.show(at: t)
                if first == nil, tracker.ride?.isAt?.seq == hops[0].nextSeq { first = t - real.arr[1] }
            }
            #expect(first.map { $0 > -4 && $0 < 9 } == true, "seed \(seed): \(first ?? -999)")
        }
    }

    /// The station still has them on its ways in the first seconds of a ride: it does not throw them out of it.
    @Test func theStationDoesNotEndARideJustBegun() {
        var tried = 0
        for seed in 1 ... 20 {
            var d = Dice(71_900 + seed)
            let line = RideLine.bends(6000), real = RealRide(line, stops: [300, 2600, 5200], from: 100_000, cruise: 20),
                hops = real.hops(&d, off: 3)
            var tracker = OwnTracker(), t = real.dep[0] - 60
            tracker.plan(.init(id: "own", hops: hops, length: 150, isSure: true, from: 0, to: hops[1].nextSeq))
            while t < real.dep[0] + 60 {
                t += 1
                tracker.take(LiveFix(
                    coordinate: LiveGeo.offset(line.at(real.at(t)), east: d.bell(2), north: d.bell(2)),
                    accuracy: 8,
                    time: t * 1000,
                    speed: real.speed(t),
                    course: real.speed(t) > 0.5 ? line.course(real.at(t)) : nil
                ))
                // (one fix beside the line, as between houses)
                if tracker.trial != nil {
                    t += 1
                    tracker.take(LiveFix(
                        coordinate: LiveGeo.offset(
                            line.at(real.at(t)),
                            east: 45 * cos(line.course(real.at(t)) * .pi / 180),
                            north: -45 * sin(line.course(real.at(t)) * .pi / 180)
                        ),
                        accuracy: 12,
                        time: t * 1000,
                        speed: real.speed(t),
                        course: line.course(real.at(t))
                    ))
                }
                _ = tracker.show(at: t)
                if tracker
                    .trial != nil { tried += 1; let isOut = tracker.walks(at: t); #expect(!isOut, "seed \(seed)") }
            }
            #expect(tracker.ride?.id == "own", "seed \(seed)")
        }
        #expect(tried > 20)
    }

    /// A rough fix had the dot 60 m too far on as they were known to be in it, and it halts: the dot is with it a few seconds later.
    @Test func theDotDoesNotHangAheadOfOneThatHalts() throws {
        var d = Dice(72_000)
        let line = RideLine.bends(3000), real = RealRide(line, stops: [200, 1500, 2800], from: 100_000, cruise: 12)
        var way = OwnWay(mode: .tram)
        way.take(real.hops(&d, off: 0, mode: .tram))
        func fix(_ t: Double) -> LiveFix {
            LiveFix(coordinate: line.at(900), accuracy: 6, time: t * 1000, speed: 0)
        }
        var ride = OwnRide(
            id: "own", way: way, length: 36, at: fix(200_000), place: 700, seat: 0,
            entry: .init(body: nil, dot: 760, east: 0, north: 0)
        ), last = Double.infinity
        for k in 0 ..< 150 {
            let t = 200_000 + Double(k) / 10
            if k % 10 == 0 { ride.take(fix(t)) { $0 } }
            let now = ride.show(at: t), dot = now.s + ride.seatDrawn + ride.ahead
            #expect(k == 0 || last - dot < 6, "no leap back")
            last = dot
        }
        #expect(!ride.isEntering)
        #expect(abs(last - 700) < 15, "\(last)")
    }

    /// In the open, with a phone that counts no steps or tells of them late: the tram stands at their stop, and goes on standing there.
    /// - Returns: when they were out of it (s from when they began to walk)
    private func inTheOpen(walksAfter: Double?, along: Double, seed: Int) -> Double? {
        var d = Dice(71_000 + seed)
        let line = RideLine.bends(3000), real = RealRide(
            line,
            stops: [200, 700, 1300, 2000],
            from: 100_000,
            cruise: 12,
            dwell: 90
        ), hops = real.hops(&d, off: 3)
        var tracker = OwnTracker(), t = real.dep[0] - 30, walked = 0.0, off = (east: 0.0, north: 0.0)
        tracker.plan(.init(id: "own", hops: hops, length: 36, isSure: true, from: 0, to: hops[1].nextSeq))
        let there = real.arr[2], from = there + (walksAfter ?? .infinity)
        while t < there + 60 {
            t += 1
            let isWalking = t > from, v = isWalking ? 1.25 + 0.2 * d.bell(1) : max(0, real.speed(t)), at = real.at(min(
                t,
                there + 20
            ))
            if isWalking { walked += v }
            off = (0.9 * off.east + d.bell(1.2), 0.9 * off.north + d.bell(1.2))
            let course = line.course(at) + along
            var p = line.at(at)
            p = LiveGeo.offset(
                p,
                east: walked * sin(course * .pi / 180) + off.east,
                north: walked * cos(course * .pi / 180) + off.north
            )
            tracker.take(LiveFix(
                coordinate: p,
                accuracy: 12,
                time: t * 1000,
                speed: v,
                course: v > 0.5 ? (isWalking ? course : line.course(at)) : nil
            ))
            _ = tracker.show(at: t)
            if t > there - 20, tracker.ride == nil { return t - (walksAfter == nil ? there : from) }
        }
        return nil
    }
    /// Along the tram, back beside it, or away from the line: they are let go within some ten seconds.
    @Test(arguments: [0.0, 180, 90]) func whoWalksOffInTheOpenIsOutSoon(along: Double) {
        let all = (1 ... 40).map { inTheOpen(walksAfter: 8, along: along, seed: $0) }
        #expect(
            all.allSatisfy { $0.map { (3 ... 15).contains($0) } == true },
            "\(all.map { $0.map { Int($0) } ?? -1 })"
        )
    }
    @Test func whoStaysInItInTheOpenIsNotLetGo() {
        let all = (1 ... 40).map { inTheOpen(walksAfter: nil, along: 0, seed: $0) }
        #expect(all.allSatisfy { $0 == nil || $0! > 55 }, "\(all.map { $0.map { Int($0) } ?? -1 })")
    }
}
