// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// Adversarial minute-by-minute simulations of the followed trip on the watch: thousands of random journeys from fixed seeds with chaos
/// (delays, early trains, platform changes, cancellations, missed changes that recover, bad server answers, iPhone silence and clock skew,
/// ownership switches, ends, restarts, midnight and summer-time transitions), asserting every invariant that must always hold.
nonisolated struct WatchTripAttackTests {
    // MARK: Deterministic PRNG

    private struct RNG {
        var state: UInt64
        init(seed: UInt64) {
            state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func int(_ range: ClosedRange<Int>) -> Int {
            let span = UInt64(range.upperBound - range.lowerBound + 1)
            return range.lowerBound + Int(next() % span)
        }
        mutating func double(_ range: ClosedRange<Double>) -> Double {
            let unit = Double(next() >> 11) / Double(1 << 53)
            return range.lowerBound + unit * (range.upperBound - range.lowerBound)
        }
        mutating func chance(_ p: Double) -> Bool {
            double(0 ... 1) < p
        }
        mutating func pick<T>(_ list: [T]) -> T {
            list[int(0 ... (list.count - 1))]
        }
    }

    // MARK: Calendar anchors (Switzerland, Europe/Zurich)

    /// Tuesday 8 Dec 2026 12:00 CET.
    private static let winterNoon = 1_796_727_600.0
    /// Saturday 28 Mar 2026 23:00 CET (3 h before summer-time jump Sun 29 Mar 02:00 -> 03:00).
    private static let dstSpringSat23: Double = {
        var dc = DateComponents(year: 2026, month: 3, day: 28, hour: 23, minute: 0)
        dc.timeZone = TimeZone(identifier: "Europe/Zurich")
        return SwissMidnight.calendar.date(from: dc)!.timeIntervalSince1970
    }()
    /// Saturday 24 Oct 2026 23:00 CEST (4 h before winter-time jump Sun 25 Oct 03:00 -> 02:00).
    private static let dstFallSat23: Double = {
        var dc = DateComponents(year: 2026, month: 10, day: 24, hour: 23, minute: 0)
        dc.timeZone = TimeZone(identifier: "Europe/Zurich")
        return SwissMidnight.calendar.date(from: dc)!.timeIntervalSince1970
    }()
    /// Monday 7 Dec 2026 23:15 CET (crossing ordinary midnight).
    private static let midnightBase = winterNoon - 12 * 3600 - 45 * 60

    private static let stops = [
        "Münchenbuchsee", "Bern", "Olten", "Zürich HB", "Winterthur", "Uster",
        "Basel SBB", "Luzern", "Thun", "Biel/Bienne", "Genève", "Lausanne"
    ]
    private static let lines = [
        ("S3", "S", "3"), ("IC 8", "IC", "8"), ("IC 6", "IC", "6"),
        ("IR 15", "IR", "15"), ("S15", "S", "15"), ("10", "B", "10"), ("9", "T", "9")
    ]
    private static let platforms = ["1", "2", "3", "4", "7", "8", "11", "12", "41/42", "A", "B"]

    // MARK: Journey generation

    private struct PlannedJourney {
        var planned: OutsideJourney
        var plannedDeps: [Double]
        var plannedArrs: [Double]
        var plannedPlatforms: [String?]
    }

    private func makeJourney(
        _ rng: inout RNG,
        id: String,
        base: Double,
        rideCount: Int? = nil,
        forceAsk: Bool? = nil,
        forceAsOf: Bool? = nil,
        asOfAt: Double? = nil,
        forceBefore: Double? = nil,
        forceAfter: Double? = nil
    ) -> PlannedJourney {
        let n = rideCount ?? rng.int(1 ... 5)
        let before = forceBefore ?? Double(rng.chance(0.25) ? 0 : rng.int(1 ... 20)) * 60
        let after = forceAfter ?? Double(rng.chance(0.25) ? 0 : rng.int(1 ... 20)) * 60
        let hasAskAll = forceAsk ?? !rng.chance(0.08)

        var rides: [OutsideJourney.Ride] = []
        var pDeps: [Double] = [], pArrs: [Double] = [], pPlats: [String?] = []
        var cursor = base + before
        var stopIdx = rng.int(0 ... (Self.stops.count - 1))

        for i in 0 ..< n {
            if i > 0 {
                let changeMin = rng.chance(0.2) ? rng.int(1 ... 5) : rng.int(1 ... 40)
                cursor += Double(changeMin) * 60
            }
            let durMin = rng.chance(0.18) ? rng.int(1 ... 3) : rng.int(4 ... 45)
            let dep = cursor
            let arr = dep + Double(durMin) * 60
            let from = Self.stops[stopIdx]
            stopIdx = (stopIdx + rng.int(1 ... 3)) % Self.stops.count
            let to = Self.stops[stopIdx]
            let line = rng.pick(Self.lines)
            let plat: String? = rng.chance(0.12) ? nil : rng.pick(Self.platforms)
            let canAsk = hasAskAll && !rng.chance(0.05)
            let r = OutsideJourney.Ride(
                label: line.0,
                category: line.1,
                number: line.2,
                operator: "SBB",
                toward: to,
                from: from,
                to: to,
                dep: dep,
                arr: arr,
                late: 0,
                lateArr: 0,
                platform: plat,
                planned: nil,
                kind: line.1 == "B" || line.1 == "T" ? .bay : .platform,
                trouble: nil,
                ask: canAsk ? "st:\(id):\(i):\(line.0)" : nil
            )
            rides.append(r)
            pDeps.append(dep)
            pArrs.append(arr)
            pPlats.append(plat)
            cursor = arr
        }

        let defaultAsOf = asOfAt ?? (base - Double(rng.int(0 ... 10)) * 60)
        let asOf: Double? = (forceAsOf ?? rng.chance(0.75)) ? defaultAsOf : nil
        let destination = rng.pick(Self.stops)
        let j = OutsideJourney(
            id: id,
            rides: rides,
            before: before,
            after: after,
            destination: destination,
            day: "Day \(id)",
            asOf: asOf
        )
        return PlannedJourney(planned: j, plannedDeps: pDeps, plannedArrs: pArrs, plannedPlatforms: pPlats)
    }

    private func pickAnchor(_ rng: inout RNG) -> Double {
        switch rng.int(0 ... 5) {
        case 0, 1: return Self.winterNoon + Double(rng.int(0 ... 120)) * 60
        case 2: return Self.midnightBase + Double(rng.int(0 ... 90)) * 60
        case 3: return Self.dstSpringSat23 + Double(rng.int(0 ... 180)) * 60
        case 4: return Self.dstSpringSat23 + Double(rng.int(24 * 60 ... 27 * 60)) * 60
        default: return Self.dstFallSat23 + Double(rng.int(0 ... 26 * 60)) * 60
        }
    }

    // MARK: Simulated Notification Center + Haptics (mirrors TripStore + TripNotices)

    private struct DeliveredNotice {
        var id: String
        var kind: WatchNotice.Kind
        var deliveredAt: Double
        var about: Double
        var viaForeground: Bool
        var platform: String?, leaves: Double?
        /// "Platform 5, not 2".
        var isMoved: Bool

        init(_ n: WatchNotice, at: Double, viaForeground: Bool) {
            (id, kind, deliveredAt, about) = (n.id, n.kind, at, n.about)
            (platform, leaves, self.viaForeground) = (n.platform, n.leaves, viaForeground)
            isMoved = n.kind != .trouble && n.title.contains(", " + OutsideWords.fill(OutsideWords.own.instead, ""))
        }
    }

    private struct SimulatedNoticeSystem {
        var pending: [String: WatchNotice] = [:]
        var delivered: [DeliveredNotice] = []

        mutating func firePending(upTo now: Double, sight: WatchTrips.Sight) {
            let due = pending.values.filter { $0.at <= now }.sorted { $0.at < $1.at }
            for n in due {
                pending[n.id] = nil
                if sight != .front {
                    delivered.append(DeliveredNotice(n, at: n.at, viaForeground: false))
                }
            }
        }

        mutating func apply(
            trips: inout WatchTrips,
            texts: WatchTexts,
            now: Double,
            sight: WatchTrips.Sight,
            felt: inout Double?
        ) {
            if let from = felt {
                for n in trips.due(after: from, by: now) {
                    pending[n.id] = nil
                    delivered.append(DeliveredNotice(n, at: max(from, min(now, n.at)), viaForeground: true))
                }
                felt = now
            }
            trips.tidy(now: now)
            for order in trips.sync(texts, now: now) {
                switch order {
                case .book(let n):
                    if n.at <= now, sight == .front {
                        pending[n.id] = nil
                        delivered.append(DeliveredNotice(n, at: now, viaForeground: true))
                    } else if n.at <= now {
                        pending[n.id] = nil
                        delivered.append(DeliveredNotice(n, at: now, viaForeground: false))
                    } else {
                        pending[n.id] = n
                    }
                case .cancel(let id):
                    pending[id] = nil
                }
            }
        }
    }

    // MARK: Step extraction & invariant helpers

    private func rank(of n: TripNow, in j: OutsideJourney) -> (step: Int, sub: Int)? {
        if n.tone == .trouble { return nil }
        let s = WatchTripRules.step(of: n, in: j)
        let sub = n.tone == .getOff ? 1 : 0
        return (s, sub)
    }

    private func leftKind(_ l: TripNow.Left) -> Int {
        switch l {
        case .none: 0
        case .time: 1
        case .minutes: 2
        case .seconds: 3
        }
    }

    private func makePhoneWord(
        journey j: OutsideJourney,
        texts: WatchTexts,
        truthTime: Double,
        phoneClockOffset: Double,
        since: Double,
        mode: Int
    ) -> WatchTrip {
        let stamped = truthTime + phoneClockOffset
        // (the iPhone knows how things are, whatever the watch was told of when it heard)
        var j = j
        j.asOf = truthTime
        var n: TripNow
        switch mode {
        case 0:
            n = WatchTripRules.said(j, lost: nil, texts, now: truthTime)
        case 1:
            let aheadTime = truthTime + 6 * 60
            n = WatchTripRules.said(j, lost: nil, texts, now: min(aheadTime, j.arrive + 60))
        case 2:
            let r0 = j.rides[0]
            n = TripNow(
                tone: .ride,
                symbol: r0.line.mode.symbol,
                title: "Get on \(r0.label)",
                verb: texts.words.getOn,
                place: r0.from,
                detail: "due \(OutsideClock.hm(Date(timeIntervalSince1970: r0.dep)))",
                until: Date(timeIntervalSince1970: r0.dep),
                clock: .departure,
                untilText: OutsideClock.hm(Date(timeIntervalSince1970: r0.dep)),
                start: Date(timeIntervalSince1970: j.leave),
                end: Date(timeIntervalSince1970: j.arrive),
                arrival: OutsideClock.hm(Date(timeIntervalSince1970: j.arrive))
            )
        case 3:
            n = WatchTripRules.said(j, lost: nil, texts, now: truthTime)
            n.isAhead = true
        default:
            n = WatchTripRules.said(j, lost: nil, texts, now: truthTime)
        }
        return WatchTrip(
            at: stamped,
            now: n,
            words: WatchTripRules.words(texts, destination: j.destination),
            since: since + phoneClockOffset
        )
    }

    private func mutateLive(
        _ rng: inout RNG,
        planned: PlannedJourney,
        live: inout OutsideJourney,
        now: Double
    ) {
        for i in live.rides.indices {
            var r = live.rides[i]
            let pDep = planned.plannedDeps[i], pArr = planned.plannedArrs[i]
            if now > r.arr + 10 * 60 { continue }

            let action = rng.int(0 ... 14)
            switch action {
            case 0, 1:
                let addMin = rng.int(1 ... 12)
                let newDep = max(r.dep, pDep) + Double(addMin) * 60
                let newArr = max(r.arr, pArr) + Double(addMin) * 60
                if now < r.dep + 60 {
                    r.dep = min(newDep, pDep + 25 * 60)
                    r.late = max(0, Int((r.dep - pDep) / 60))
                }
                r.arr = min(max(newArr, r.dep + 60), pArr + 25 * 60)
                r.lateArr = max(0, Int((r.arr - pArr) / 60))
            case 2:
                if rng.chance(0.5) {
                    r.dep = pDep
                    r.arr = pArr
                    r.late = 0
                    r.lateArr = 0
                } else {
                    let subMin = rng.int(1 ... 6)
                    r.dep = max(pDep, r.dep - Double(subMin) * 60)
                    r.arr = max(max(pArr, r.dep + 60), r.arr - Double(subMin) * 60)
                    r.late = max(0, Int((r.dep - pDep) / 60))
                    r.lateArr = max(0, Int((r.arr - pArr) / 60))
                }
            case 3:
                let earlyMin = rng.int(1 ... 3)
                let targetDep = pDep - Double(earlyMin) * 60
                let targetArr = max(targetDep + 60, pArr - Double(earlyMin) * 60)
                if now < r.dep {
                    r.dep = targetDep
                    r.late = 0
                }
                if now < r.arr {
                    r.arr = max(r.dep + 60, targetArr)
                    r.lateArr = 0
                }
            case 4:
                if let orig = planned.plannedPlatforms[i] {
                    if rng.chance(0.3) {
                        r.platform = orig
                        r.planned = nil
                    } else {
                        let nextPlat = rng.pick(Self.platforms)
                        r.platform = nextPlat
                        r.planned = nextPlat == orig ? nil : orig
                    }
                }
            case 5:
                if r.trouble != nil {
                    if rng.chance(0.55) { r.trouble = nil }
                } else if rng.chance(0.35) {
                    r.trouble = rng.pick([.cancelled, .from, .to])
                }
            default:
                break
            }
            // (the timetable alone takes no trouble away)
            r.isLive = rng.chance(0.8) ? true : nil
            live.rides[i] = r
        }
    }

    private func roundTrip(_ t: WatchTrips) throws -> WatchTrips {
        let data = try JSONEncoder().encode(t)
        return try JSONDecoder().decode(WatchTrips.self, from: data)
    }

    // MARK: Attack 1 — Watch-owned journeys under full chaos (400 seeds)

    @Test func attackOwnJourneysChaos() throws {
        var rng = RNG(seed: 0xA77A_C001)
        let texts = WatchTexts()

        for trial in 0 ..< 400 {
            let seed = rng.next()
            var r = RNG(seed: seed)
            let anchor = pickAnchor(&r)
            let startOffsetMin = r.chance(0.2) ? Double(r.int(-150 ... -10)) : Double(r.int(-15 ... 5))
            let startTime = anchor + startOffsetMin * 60
            let pj = makeJourney(&r, id: "own-\(trial)", base: anchor, asOfAt: startTime - Double(r.int(0 ... 10)) * 60)
            var live = pj.planned

            var trips = WatchTrips()
            let started = trips.start(pj.planned, isPhoneNear: false, now: startTime)
            #expect(started == false, "seed \(seed)")
            var notices = SimulatedNoticeSystem()
            var sight: WatchTrips.Sight = r.pick([.front, .dimmed, .away])
            var felt: Double? = sight == .front ? startTime : nil
            var asked = WatchTrips.Asked(isHasty: true)

            var inFlight: [(deliverAt: Double, heard: OutsideHeard, fails: Bool)] = []
            var truthAsOf: Double? = pj.planned.asOf
            var lastDelivered: [String: DeliveredNotice] = [:]
            var prevRank: (step: Int, sub: Int)?
            var prevWasTrouble = false
            var endedByTime = false

            let maxTime = pj.planned.arrive + 35 * 60
            var t = startTime
            notices.apply(trips: &trips, texts: texts, now: t, sight: sight, felt: &felt)

            while t <= maxTime {
                var newData = false

                notices.firePending(upTo: t, sight: sight)

                if r.chance(0.18) {
                    mutateLive(&r, planned: pj, live: &live, now: t)
                }

                var stillPending: [(deliverAt: Double, heard: OutsideHeard, fails: Bool)] = []
                for item in inFlight {
                    if item.deliverAt <= t {
                        if item.fails {
                            asked.fails += 1
                        } else {
                            let had = trips.own?.journey.rides ?? []
                            if trips.took(item.heard) {
                                newData = true
                                // (with a ride that is still ahead and that the engine has just not known, all of it is as old as it was)
                                if let at = item.heard.at, truthAsOf == nil || !zip(had, item.heard.rides)
                                    .contains(where: { $0.ask != nil && $0.arr > at && $1 == nil })
                                { truthAsOf = max(truthAsOf ?? 0, at) }
                            }
                            asked.fails = 0
                        }
                        asked.last = t
                    } else {
                        stillPending.append(item)
                    }
                }
                inFlight = stillPending

                if r.chance(0.12) {
                    let nextSight: WatchTrips.Sight = r.pick([.front, .dimmed, .away])
                    if nextSight != sight {
                        sight = nextSight
                        felt = sight == .front ? t : nil
                        if sight == .front { asked.isHasty = true }
                    }
                }

                if r.chance(0.015) {
                    trips = try roundTrip(trips)
                    felt = sight == .front ? t : nil
                }

                notices.apply(trips: &trips, texts: texts, now: t, sight: sight, felt: &felt)

                let shown = trips.shown(texts, now: t)
                if let askAt = trips.nextAsk(asked, sight, now: t) {
                    #expect(sight != .away, "seed \(seed): asked while away")
                    #expect(shown != nil, "seed \(seed): asked after end at \(t)")
                    if askAt <= t, inFlight.count < 2 {
                        asked.isHasty = false
                        let fails = r.chance(0.22)
                        let latency = r.chance(0.25) ? r.double(15 ... 150) : r.double(0.5 ... 5)
                        let payloadRides: [OutsideJourney.Ride?] = live.rides.map { ride in
                            ride.ask == nil ? nil : (r.chance(0.06) ? nil : ride)
                        }
                        let h = OutsideHeard(rides: payloadRides, at: t, tried: t)
                        inFlight.append((t + latency, h, fails))
                    }
                } else if shown == nil {
                    #expect(trips.asking(now: t) == nil, "seed \(seed): asking non-nil after end")
                    #expect(trips.nextRefresh(now: t) == nil, "seed \(seed): refresh non-nil after end")
                }

                if let s = shown {
                    #expect(!endedByTime, "seed \(seed): trip resurrected after ending by time at \(t)")
                    #expect(s.isPhones == false, "seed \(seed): own trip marked isPhones")
                    let j = try #require(s.journey, "seed \(seed)")

                    if let until = s.now.until?.timeIntervalSince1970 {
                        #expect(until > t, "seed \(seed): own trip until \(until) <= now \(t) (\(s.now.title))")
                    }
                    switch s.now.left(now: Date(timeIntervalSince1970: t)) {
                    case .minutes(let range), .seconds(let range):
                        #expect(range.lowerBound < range.upperBound, "seed \(seed): inverted countdown")
                    case .none, .time:
                        break
                    }

                    let hasAsk = j.rides
                        .contains { $0.ask != nil && ($0.arr > t || (truthAsOf ?? 0) < $0.arr - WatchTripRules.againS) }
                    if !s.isStale && j.leave - t < 3600 && hasAsk {
                        let age = truthAsOf.map { t - $0 } ?? .infinity
                        #expect(
                            age < WatchTripRules.oldS,
                            "seed \(seed): shown fresh (isStale=false) when real live age is \(age)s (asOf=\(String(describing: truthAsOf))) at t=\(t)"
                        )
                    }

                    let curRank = rank(of: s.now, in: j)
                    if !newData {
                        if prevWasTrouble {
                            #expect(s.now.tone == .trouble, "seed \(seed): left trouble without new data at t=\(t)")
                        } else if let pr = prevRank, let cr = curRank {
                            #expect(
                                cr.step > pr.step || (cr.step == pr.step && cr.sub >= pr.sub),
                                "seed \(seed): step went backwards \(pr) -> \(cr) without new data at t=\(t)"
                            )
                        }
                    }
                    prevRank = curRank
                    prevWasTrouble = s.now.tone == .trouble
                } else {
                    endedByTime = true
                    prevRank = nil
                    prevWasTrouble = false
                }

                while let d = notices.delivered.first {
                    notices.delivered.removeFirst()
                    if d.kind == .trouble { continue }
                    let last = lastDelivered.updateValue(d, forKey: d.id)
                    if d.isMoved {
                        #expect(d.deliveredAt < d.leaves ?? 0, "seed \(seed): platform of \(d.id) told after it left")
                        #expect(
                            d.platform != nil && d.platform != last?.platform,
                            "seed \(seed): \(d.id) same platform"
                        )
                        continue
                    }
                    #expect(d.deliveredAt <= d.about + 0.001, "seed \(seed): notice \(d.id) delivered after about")
                    if d.kind == .leave {
                        #expect(last == nil, "seed \(seed): trip.leave delivered more than once")
                    } else if let last {
                        #expect(
                            d.about - last.about >= WatchTripRules.againS,
                            "seed \(seed): \(d.id) delivered twice for about \(last.about) then \(d.about)"
                        )
                    }
                }

                t += 60
            }

            let farAfter = max(t, max(live.arrive, pj.planned.arrive)) + WatchTripRules.unheardS + 60
            notices.firePending(upTo: farAfter, sight: .front)
            notices.apply(trips: &trips, texts: texts, now: farAfter, sight: .front, felt: &felt)
            #expect(trips.shown(texts, now: farAfter) == nil, "seed \(seed): trip did not go away")
            #expect(trips.followed(now: farAfter) == nil, "seed \(seed): followed did not go away")
            #expect(trips.asking(now: farAfter) == nil, "seed \(seed): asking after end")
            #expect(trips.nextAsk(asked, .front, now: farAfter) == nil, "seed \(seed): nextAsk after end")
            #expect(trips.nextRefresh(now: farAfter) == nil, "seed \(seed): nextRefresh after end")
            #expect(notices.pending.isEmpty, "seed \(seed): pending notices left after trip end")
        }
    }

    // MARK: Attack 2 — Clean own journeys must remind for EVERY ride (and leave) exactly once (300 seeds)

    @Test func attackEveryRideRemindedWhenNotToldByPhone() throws {
        var rng = RNG(seed: 0xA77A_C002)
        let texts = WatchTexts()

        for trial in 0 ..< 300 {
            let seed = rng.next()
            var r = RNG(seed: seed)
            let anchor = pickAnchor(&r)
            let startTime = anchor - Double(r.int(5 ... 30)) * 60
            let pj = makeJourney(
                &r,
                id: "rem-\(trial)",
                base: anchor,
                forceAsk: true,
                forceAsOf: true,
                asOfAt: startTime
            )
            var live = pj.planned

            var trips = WatchTrips()
            _ = trips.start(pj.planned, isPhoneNear: false, now: startTime)
            var notices = SimulatedNoticeSystem()
            var sight: WatchTrips.Sight = r.pick([.front, .dimmed, .away])
            var felt: Double? = sight == .front ? startTime : nil

            var deliveredIDs: [String: [DeliveredNotice]] = [:]
            var t = startTime
            notices.apply(trips: &trips, texts: texts, now: t, sight: sight, felt: &felt)

            while t <= live.arrive + WatchTripRules.unheardS + 120 {
                notices.firePending(upTo: t, sight: sight)
                if let from = felt {
                    for n in trips.due(after: from, by: t) {
                        notices.pending[n.id] = nil
                        notices.delivered.append(DeliveredNotice(n, at: max(from, min(t, n.at)), viaForeground: true))
                    }
                    felt = t
                }

                if r.chance(0.08) {
                    let i = r.int(0 ... (live.rides.count - 1))
                    let alreadyAdded = live.rides[i].dep - pj.plannedDeps[i]
                    if t < live.rides[i].dep - 120, alreadyAdded < 360 {
                        let maxShift: Double = i + 1 < live.rides.count
                            ? max(0, live.rides[i + 1].dep - live.rides[i].arr - 60)
                            : 180
                        if maxShift >= 60 {
                            let shift = Double(r.int(1 ... min(3, Int(maxShift / 60)))) * 60
                            live.rides[i].dep += shift
                            live.rides[i].arr += shift
                            live.rides[i].late += Int(shift / 60)
                            live.rides[i].lateArr += Int(shift / 60)
                            trips.took(OutsideHeard(rides: live.rides, at: t, tried: t))
                        }
                    }
                }
                if r.chance(0.1) {
                    sight = r.pick([.front, .dimmed, .away])
                    felt = sight == .front ? t : nil
                }
                if r.chance(0.015) {
                    trips = try roundTrip(trips)
                    felt = sight == .front ? t : nil
                }

                notices.apply(trips: &trips, texts: texts, now: t, sight: sight, felt: &felt)
                while let d = notices.delivered.first {
                    notices.delivered.removeFirst()
                    deliveredIDs[d.id, default: []].append(d)
                }
                t += 60
            }

            let leaves = deliveredIDs[WatchTrips.leaveID] ?? []
            #expect(leaves.count == 1, "seed \(seed): expected 1 leave notice, got \(leaves.count)")
            if let l = leaves.first {
                #expect(l.deliveredAt <= l.about, "seed \(seed): leave delivered after leave time")
            }
            for i in live.rides.indices {
                let id = WatchTrips.offID(i)
                let got = deliveredIDs[id] ?? []
                #expect(got.count == 1, "seed \(seed): ride \(i) expected 1 reminder, got \(got.count)")
                if let g = got.first {
                    #expect(g.deliveredAt <= g.about, "seed \(seed): ride \(i) delivered after arrival")
                }
            }
            #expect(notices.pending.isEmpty, "seed \(seed): leftover pending notices")
        }
    }

    // MARK: Attack 3 — iPhone-followed journeys (silence, clock +/-3 min off, restarts, fallback) (400 seeds)

    @Test func attackPhoneFollowedChaos() throws {
        var rng = RNG(seed: 0xA77A_C003)
        let texts = WatchTexts()

        for trial in 0 ..< 400 {
            let seed = rng.next()
            var r = RNG(seed: seed)
            let anchor = pickAnchor(&r)
            let startTime = anchor - Double(r.int(5 ... 45)) * 60
            let pj = makeJourney(&r, id: "ph-\(trial)", base: anchor, asOfAt: startTime)
            var live = pj.planned
            live.id = OutsideJourney.followed

            let phoneOffset: Double = r.pick([0, 180, -180])
            let tripSince = startTime

            var trips = WatchTrips()
            var notices = SimulatedNoticeSystem()
            let sight: WatchTrips.Sight = .front
            var felt: Double? = startTime
            var asked = WatchTrips.Asked()
            var lastNews: WatchNews?
            var lastPhoneTruthAt: Double = 0
            // When the iPhone heard the live times last, and when what the watch has of them is from.
            var phoneAsOf = live.asOf, lastJourneyTruthAsOf: Double?
            // (a letter that is read again once its trip was forgotten: when it came nobody knows any more, and an iPhone's clock that is ahead makes it younger by that)
            var slack = 0.0
            var silentUntil: Double = startTime
            var prevRank: (step: Int, sub: Int)?
            var prevWasTrouble = false

            let maxTime = pj.planned.arrive + 35 * 60
            var t = startTime

            while t <= maxTime {
                var newData = false

                if r.chance(0.12) {
                    mutateLive(&r, planned: pj, live: &live, now: t)
                }

                if t >= silentUntil && r.chance(0.08) {
                    silentUntil = t + Double(r.int(5 ... 60)) * 60
                }

                let phoneOnline = t >= silentUntil
                if phoneOnline && (lastNews == nil || r.chance(0.35)) {
                    let wordMode: Int
                    if r.chance(0.08) { wordMode = 3 }
                    else if r.chance(0.15) { wordMode = 1 }
                    else if t >= live.rides[0].dep && t < live.rides[0].dep + 120 && r.chance(0.25) { wordMode = 2 }
                    else { wordMode = 0 }

                    let w = makePhoneWord(
                        journey: live,
                        texts: texts,
                        truthTime: t,
                        phoneClockOffset: phoneOffset,
                        since: tripSince,
                        mode: wordMode
                    )
                    let isFullNews = lastNews == nil || r.chance(0.4)
                    var news: WatchNews
                    if isFullNews {
                        var j = live
                        let phoneHasServer = r.chance(0.75)
                        if phoneHasServer { phoneAsOf = t }
                        // (by its own clock, and in steps of ten minutes)
                        j.asOf = phoneAsOf.map { (($0 + phoneOffset) / 600).rounded(.down) * 600 }
                        let includeJourney = r.chance(0.92), saysWhen = r.chance(0.8)
                        if includeJourney {
                            lastJourneyTruthAsOf = [lastJourneyTruthAsOf, phoneAsOf].compactMap(\.self).max()
                        }
                        news = WatchNews(
                            at: t + phoneOffset,
                            state: .none,
                            words: .own,
                            journeys: includeJourney ? [j] : [],
                            heard: saysWhen ? phoneAsOf.map { $0 + phoneOffset } : nil,
                            trip: r.chance(0.9) ? w : nil
                        )
                    } else {
                        news = lastNews!
                        news.trip = w
                    }
                    lastNews = news
                    if !w.now.isAhead { lastPhoneTruthAt = max(lastPhoneTruthAt, t) }
                    if !isFullNews, trips.phones == nil { slack = max(0, phoneOffset) }
                    _ = trips.hear(news, now: t)
                    newData = true
                }

                if let askAt = trips.nextAsk(asked, sight, now: t), askAt <= t {
                    if r.chance(0.75) {
                        if trips.took(OutsideHeard(rides: live.rides, at: t, tried: t)) {
                            newData = true
                            lastJourneyTruthAsOf = max(lastJourneyTruthAsOf ?? 0, t)
                        }
                        asked.fails = 0
                    } else {
                        asked.fails += 1
                    }
                    asked.last = t
                }

                if r.chance(0.015) {
                    trips = try roundTrip(trips)
                    if let kept = lastNews {
                        if trips.phones == nil { slack = max(0, phoneOffset) }
                        _ = trips.hear(kept, now: t)
                    }
                }

                notices.apply(trips: &trips, texts: texts, now: t, sight: sight, felt: &felt)

                #expect(trips.notices(texts, now: t).isEmpty, "seed \(seed): watch generated notices for phone trip")
                #expect(notices.pending.isEmpty, "seed \(seed): pending notices for phone trip")
                #expect(notices.delivered.isEmpty, "seed \(seed): delivered notices for phone trip")

                let shown = trips.shown(texts, now: t)
                if let s = shown {
                    if s.now.tone != .trouble, s.now.tone != .arrived, let until = s.now.until?.timeIntervalSince1970 {
                        if !s.isPhones {
                            #expect(until > t, "seed \(seed): fallback until \(until) <= now \(t) (\(s.now.title))")
                        } else if s.journey != nil {
                            let limit = s.now.clock == .leave ? until : until + OutsideJourney.grace
                            #expect(limit > t, "seed \(seed): phone word until \(until) expired past grace at \(t)")
                        }
                    }

                    if !s.isStale {
                        if s.isPhones && s.now.tone != .arrived {
                            #expect(
                                t - lastPhoneTruthAt < WatchTripRules.oldS + max(0, -phoneOffset),
                                "seed \(seed): phone word shown fresh \(t - lastPhoneTruthAt)s after last real word"
                            )
                        } else if !s.isPhones, let j = s.journey {
                            let known = (lastJourneyTruthAsOf ?? 0) + slack
                            let hasOpen = j.rides
                                .contains {
                                    $0.ask != nil && ($0.arr > t || known < $0.arr - WatchTripRules.againS)
                                }
                            if j.leave - t < 3600 && hasOpen {
                                let age = lastJourneyTruthAsOf.map { t - $0 } ?? .infinity
                                #expect(
                                    age < WatchTripRules.oldS + slack,
                                    "seed \(seed): fallback shown fresh when real journey live age is \(age)s (asOf=\(String(describing: j.asOf)), truth=\(String(describing: lastJourneyTruthAsOf))) at t=\(t)"
                                )
                            }
                            if let shownAsOf = s.now.asOf?.timeIntervalSince1970 {
                                #expect(
                                    shownAsOf <= t + 0.001,
                                    "seed \(seed): asOf in the future (\(shownAsOf) > \(t))"
                                )
                            }
                        }
                    }

                    if let j = s.journey {
                        let curRank = rank(of: s.now, in: j)
                        if !newData {
                            if prevWasTrouble {
                                #expect(s.now.tone == .trouble, "seed \(seed): left trouble without new data")
                            } else if let pr = prevRank, let cr = curRank {
                                #expect(
                                    cr.step > pr.step || (cr.step == pr.step && cr.sub >= pr.sub),
                                    "seed \(seed): phone trip step went backwards \(pr) -> \(cr) without new data"
                                )
                                if !s.isPhones && pr.step == 1 && cr.step >= 2 && t < j.rides[0].dep {
                                    Issue
                                        .record(
                                            "seed \(seed): jumped from step 1 to step \(cr.step) before ride 0 departs"
                                        )
                                }
                            }
                        }
                        prevRank = curRank
                        prevWasTrouble = s.now.tone == .trouble
                    }
                } else {
                    #expect(
                        trips.asking(now: t) == nil && trips.nextAsk(asked, sight, now: t) == nil,
                        "seed \(seed): asking after phone trip ended"
                    )
                    #expect(!trips.asksPhone(last: 0, now: t), "seed \(seed): asksPhone returned true after trip ended")
                    prevRank = nil
                    prevWasTrouble = false
                }

                t += 60
            }

            let farAfter = max(t, max(live.arrive, pj.planned.arrive)) + WatchTripRules.unheardS + 600
            trips.tidy(now: farAfter)
            #expect(trips.shown(texts, now: farAfter) == nil, "seed \(seed): phone trip did not go away")
            #expect(trips.followed(now: farAfter) == nil, "seed \(seed): phone followed did not go away")
            #expect(!trips.asksPhone(last: 0, now: farAfter), "seed \(seed): asksPhone still true far after end")
        }
    }

    // MARK: Attack 4 — Ownership switches, ends on either side, second trips, restarts (350 seeds)

    @Test func attackOwnershipEndAndReplacement() throws {
        var rng = RNG(seed: 0xA77A_C004)
        let texts = WatchTexts()

        for trial in 0 ..< 350 {
            let seed = rng.next()
            var r = RNG(seed: seed)
            let anchor = pickAnchor(&r)
            let startTime = anchor - 600
            let tripA = makeJourney(&r, id: "A-\(trial)", base: anchor, asOfAt: startTime)
            let tripB = makeJourney(
                &r,
                id: "B-\(trial)",
                base: anchor + Double(r.int(10 ... 40)) * 60,
                asOfAt: startTime
            )
            var currentA = tripA.planned
            var currentB = tripB.planned
            currentA.id = OutsideJourney.followed
            currentB.id = OutsideJourney.followed

            var trips = WatchTrips()
            var notices = SimulatedNoticeSystem()
            var sight: WatchTrips.Sight = .front
            var felt: Double? = startTime
            var t = startTime
            var phoneTrip: (journey: OutsideJourney, since: Double)?

            for stepIdx in 0 ..< 120 {
                notices.firePending(upTo: t, sight: sight)
                let op = r.int(0 ... 11)
                switch op {
                case 0:
                    let near = r.chance(0.5)
                    if trips.start(tripA.planned, isPhoneNear: near, now: t) { phoneTrip = nil }
                case 1:
                    let near = r.chance(0.5)
                    if trips.start(tripB.planned, isPhoneNear: near, now: t) { phoneTrip = nil }
                case 2:
                    _ = trips.end(now: t)
                    notices.apply(trips: &trips, texts: texts, now: t, sight: sight, felt: &felt)
                    #expect(
                        trips.shown(texts, now: t) == nil,
                        "seed \(seed) step \(stepIdx): shown non-nil right after end"
                    )
                    #expect(notices.pending.isEmpty, "seed \(seed) step \(stepIdx): notices left pending after end")
                case 3:
                    let j = r.chance(0.5) ? currentA : currentB
                    phoneTrip = (j, t)
                    let w = makePhoneWord(
                        journey: j,
                        texts: texts,
                        truthTime: t,
                        phoneClockOffset: 0,
                        since: t,
                        mode: 0
                    )
                    let news = WatchNews(at: t, state: .none, words: .own, journeys: [j], trip: w)
                    if trips.hear(news, now: t) { phoneTrip = nil }
                case 4:
                    if let pt = phoneTrip {
                        let w = makePhoneWord(
                            journey: pt.journey,
                            texts: texts,
                            truthTime: t,
                            phoneClockOffset: 0,
                            since: pt.since,
                            mode: 0
                        )
                        let news = WatchNews(at: t, state: .none, words: .own, journeys: [pt.journey], trip: w)
                        if trips.hear(news, now: t) { phoneTrip = nil }
                    }
                case 5:
                    phoneTrip = nil
                    let news = WatchNews(at: t, state: .none, words: .own, journeys: [], trip: nil)
                    _ = trips.hear(news, now: t)
                case 6:
                    if r.chance(0.25) { trips = try roundTrip(trips) }
                case 7:
                    sight = r.pick([.front, .dimmed, .away])
                    felt = sight == .front ? t : nil
                default:
                    if let o = trips.own {
                        trips.took(OutsideHeard(rides: o.journey.rides, at: t, tried: t))
                    }
                }

                notices.apply(trips: &trips, texts: texts, now: t, sight: sight, felt: &felt)

                #expect(
                    trips.own == nil || trips.phones == nil,
                    "seed \(seed) step \(stepIdx): BOTH own and phones are non-nil"
                )
                if trips.own == nil {
                    #expect(notices.pending.isEmpty, "seed \(seed) step \(stepIdx): pending notices with own == nil")
                }

                t += 60
            }

            let endAll = max(t, max(tripA.planned.arrive, tripB.planned.arrive)) + WatchTripRules.unheardS + 600
            notices.firePending(upTo: endAll, sight: .front)
            notices.apply(trips: &trips, texts: texts, now: endAll, sight: .front, felt: &felt)
            #expect(trips.shown(texts, now: endAll) == nil, "seed \(seed): did not go away at endAll")
            #expect(notices.pending.isEmpty, "seed \(seed): pending notices left at endAll")
        }
    }

    // MARK: Attack 5 — `turn(after:)` completeness across midnight, DST, own & phone modes (250 seeds)

    @Test func attackTurnsFindEveryChange() throws {
        var rng = RNG(seed: 0xA77A_C005)
        let texts = WatchTexts()

        for trial in 0 ..< 250 {
            let seed = rng.next()
            var r = RNG(seed: seed)
            let anchor = pickAnchor(&r)
            let startOffset = r.chance(0.25) ? Double(r.int(-2600 ... -1200)) * 60 : Double(r.int(-120 ... 0)) * 60
            let startTime = anchor + startOffset
            let pj = makeJourney(&r, id: "turn-\(trial)", base: anchor, asOfAt: startTime)
            let j = pj.planned

            let isPhoneMode = r.chance(0.4)
            var trips = WatchTrips()

            if isPhoneMode {
                var fj = j
                fj.id = OutsideJourney.followed
                let mode = r.pick([0, 1, 0])
                let w: WatchTrip? = r.chance(0.15) ? nil : makePhoneWord(
                    journey: fj,
                    texts: texts,
                    truthTime: startTime,
                    phoneClockOffset: 0,
                    since: startTime,
                    mode: mode
                )
                let news = WatchNews(at: startTime, state: .none, words: .own, journeys: [fj], trip: w)
                _ = trips.hear(news, now: startTime)
            } else {
                _ = trips.start(j, isPhoneNear: false, now: startTime)
                _ = trips.sync(texts, now: startTime)
            }

            var cursor = startTime
            var steps = 0
            let eps = 0.05

            while let next = trips.turn(after: cursor), steps < 400 {
                #expect(next > cursor, "seed \(seed): turn did not advance")
                if next - cursor > 2 * eps {
                    let a = trips.shown(texts, now: cursor + eps)
                    let b = trips.shown(texts, now: next - eps)
                    #expect(a == b, "seed \(seed): shown changed between \(cursor) and \(next)")
                    if let a, let b {
                        let la = leftKind(a.now.left(now: Date(timeIntervalSince1970: cursor + eps)))
                        let lb = leftKind(b.now.left(now: Date(timeIntervalSince1970: next - eps)))
                        #expect(
                            la == lb,
                            "seed \(seed): TripNow.left mode changed (\(la) -> \(lb)) inside (\(cursor), \(next))"
                        )
                    }
                    let apA = trips.asksPhone(last: 0, now: cursor + eps)
                    let apB = trips.asksPhone(last: 0, now: next - eps)
                    #expect(apA == apB, "seed \(seed): asksPhone flipped inside (\(cursor), \(next))")
                }
                cursor = next
                steps += 1
            }

            #expect(steps < 400, "seed \(seed): too many turns (\(steps))")
            #expect(
                trips.shown(texts, now: cursor) == nil,
                "seed \(seed): shown still non-nil after final turn \(cursor)"
            )
        }
    }

    // MARK: Attack 6 — Asking cadence, backoff, refresh, and protobuf/clock fuzz (300 seeds)

    @Test func attackAskingPausesRefreshAndProtobuf() throws {
        var rng = RNG(seed: 0xA77A_C006)
        let texts = WatchTexts()

        for trial in 0 ..< 300 {
            let seed = rng.next()
            var r = RNG(seed: seed)
            let anchor = pickAnchor(&r)
            let startTime = anchor - 8 * 3600
            let pj = makeJourney(
                &r,
                id: "ask-\(trial)",
                base: anchor,
                forceAsk: true,
                forceAsOf: true,
                asOfAt: startTime
            )

            for sight in [WatchTrips.Sight.front, .dimmed] {
                var j = pj.planned
                var trips = WatchTrips()
                _ = trips.start(j, isPhoneNear: false, now: startTime)
                _ = trips.sync(texts, now: startTime)

                let mult: Double = sight == .dimmed ? 2 : 1
                var t = startTime
                var asked = WatchTrips.Asked(last: startTime)
                let endTime = j.arrive + WatchTripRules.unheardS + 600
                var checkedBackoff = false

                while t <= endTime {
                    // Check background refresh bounds while out of sight
                    if let ref = trips.nextRefresh(now: t) {
                        if j.leave - t > 4500 {
                            #expect(ref == j.leave - 3600, "seed \(seed): unexpected far refresh")
                        } else {
                            #expect(
                                ref >= t + 600 && ref < t + 1500,
                                "seed \(seed): refresh \(ref - t)s out of [600, 1500)"
                            )
                        }
                    }

                    guard let next = trips.nextAsk(asked, sight, now: t) else {
                        #expect(trips.asking(now: t) == nil, "seed \(seed): nextAsk nil while asking non-nil")
                        break
                    }
                    let wait = next - t
                    let left = j.leave - t
                    let nearest = j.rides.flatMap { [$0.dep, $0.arr] }.filter { $0 > t }.min() ?? .infinity
                    let expected: Double = (left > 6 * 3600 ? 3600 : left > 3600 ? 900 : nearest - t < 300 ? 30 : 60) *
                        mult
                    #expect(wait >= 0 && wait <= expected + 0.001, "seed \(seed): wait \(wait) > expected \(expected)")
                    if left <= 3600 && nearest - t < 300 {
                        #expect(wait >= 30 * mult - 0.001, "seed \(seed): wait \(wait) < \(30 * mult)")
                    }
                    if !checkedBackoff {
                        checkedBackoff = true
                        let hasty = try #require(trips.nextAsk(.init(last: t, isHasty: true), sight, now: t))
                        #expect(hasty >= t + 20 - 0.001, "seed \(seed): hasty ask shorter than 20 s")
                        for f in 1 ... 7 {
                            let back = try #require(trips.nextAsk(.init(last: t, fails: f), sight, now: t)) - t
                            #expect(
                                back == min(15 * pow(2, Double(min(f, 6) - 1)), 300),
                                "seed \(seed): bad backoff for fails=\(f)"
                            )
                        }
                    }

                    let nextT = max(next, t + 1)
                    j.asOf = nextT
                    trips.took(OutsideHeard(rides: j.rides, at: nextT, tried: nextT))
                    asked = WatchTrips.Asked(last: nextT)
                    t = nextT
                }
            }

            // No asking when iPhone already said `.arrived`
            var fj = pj.planned
            fj.id = OutsideJourney.followed
            let arrivedAt = fj.rides.last!.arr - 180
            let arrivedWord = WatchTrip(
                at: arrivedAt,
                now: TripNow(
                    tone: .arrived,
                    symbol: "flag.checkered",
                    title: "Arrived",
                    start: Date(timeIntervalSince1970: fj.leave),
                    end: Date(timeIntervalSince1970: fj.arrive),
                    arrival: OutsideClock.hm(Date(timeIntervalSince1970: fj.arrive))
                ),
                words: WatchTripRules.words(texts, destination: fj.destination),
                since: startTime
            )
            var pt = WatchTrips()
            _ = pt.hear(
                WatchNews(at: arrivedAt, state: .none, words: .own, journeys: [fj], trip: arrivedWord),
                now: arrivedAt
            )
            let afterArrived = arrivedAt + 300
            #expect(pt.asking(now: afterArrived) == nil && pt.nextAsk(.init(), .front, now: afterArrived) == nil)

            // Protobuf `OutsideTrip.ride` + `PhoneClock` + `TripNow.onPhone` round-trip fuzz
            let depSec = UInt64(anchor + 600), arrSec = UInt64(anchor + 1800)
            let delayMin = r.int(-3 ... 15)
            let liveDep = UInt64(Int64(depSec) + Int64(delayMin) * 60)
            let liveArr = UInt64(Int64(arrSec) + Int64(delayMin) * 60)
            let cancelled = r.chance(0.2), skipFrom = r.chance(0.15), skipTo = r.chance(0.15)
            let plat = r.pick(["7", "7AB", "41/42", "Kante B", ""])
            let plannedPlat = r.pick(["", "7", "3"])
            let bytes = buildTripProto(
                name: "IC 8", category: "IC", mode: 0, headsign: "Zürich HB",
                cancelled: cancelled,
                fromStation: "Bern", fromLabel: plat, fromPlanned: plannedPlat, dep: liveDep, aimedDep: depSec,
                fromSkipped: skipFrom,
                toStation: "Zürich HB", arr: liveArr, aimedArr: arrSec, toSkipped: skipTo, live: true
            )
            let parsed = try #require(try OutsideTrip.ride(bytes[...], "st:fuzz:\(trial)"))
            #expect(parsed.dep == Double(liveDep) && parsed.arr == Double(liveArr))
            #expect(parsed.late == max(0, delayMin) && parsed.lateArr == max(0, delayMin))
            let expectedTrouble: OutsideJourney.Ride
                .Trouble? = cancelled ? .cancelled : skipFrom ? .from : skipTo ? .to : nil
            #expect(parsed.trouble == expectedTrouble)
            // Watch clock skew +/- 3 min: `onPhone(ahead:)` shifts dates cleanly while keeping displayed clock strings
            let skew = r.pick([-180.0, 0, 180.0])
            let clock = PhoneClock(error: skew, wall: anchor - skew, steady: 500)
            let recovered = (anchor - skew + 60) + clock.error(wall: anchor - skew + 60, steady: 560)
            #expect(abs(recovered - (anchor + 60)) < 0.001)
            let sample = pj.planned.said(texts.words, now: anchor - 60)
            let shifted = sample.onPhone(ahead: skew)
            #expect(shifted.untilText == sample.untilText && shifted.arrival == sample.arrival)
            if let u = sample.until {
                #expect(shifted.until == u.addingTimeInterval(-skew))
            }
        }
    }

    // MARK: Attack 7 — The iPhone goes away on the way: every stop still to come is told once, and nothing once it is back (250 seeds)

    @Test func attackTheIPhoneGoesAwayOnTheWay() {
        var rng = RNG(seed: 0xA77A_C007)
        let texts = WatchTexts()

        for trial in 0 ..< 250 {
            let seed = rng.next()
            var r = RNG(seed: seed)
            let anchor = pickAnchor(&r)
            var j = makeJourney(
                &r,
                id: "away-\(trial)",
                base: anchor,
                forceAsk: true,
                forceAsOf: true,
                asOfAt: anchor
            ).planned
            j.id = OutsideJourney.followed
            func news(_ t: Double) -> WatchNews {
                let w = makePhoneWord(
                    journey: j,
                    texts: texts,
                    truthTime: t,
                    phoneClockOffset: 0,
                    since: anchor,
                    mode: 0
                )
                return WatchNews(at: t, state: .none, words: .own, journeys: [j], heard: t, trip: w)
            }
            // Its last word, somewhere under way.
            let last = anchor + Double(r.int(0 ... max(0, Int((j.arrive - anchor) / 60) - 1))) * 60
            let back: Double? = r.chance(0.4) ? last + Double(r.int(3 ... 60)) * 60 : nil
            var trips = WatchTrips()
            _ = trips.hear(news(last), now: last)
            var notices = SimulatedNoticeSystem()
            var felt: Double? = last, taken: Double?
            var told: [String: Int] = [:]

            var t = last
            while t <= j.arrive + WatchTripRules.unheardS + 120 {
                notices.firePending(upTo: t, sight: .front)
                if t == back { _ = trips.hear(news(t), now: t) }
                if trips.takeOver(alone: t == back ? nil : t - last, now: t) { taken = t }
                notices.apply(trips: &trips, texts: texts, now: t, sight: .front, felt: &felt)
                for d in notices.delivered {
                    told[d.id, default: 0] += 1
                    #expect(d.deliveredAt <= d.about, "seed \(seed): \(d.id) told after it")
                }
                notices.delivered = []
                if t == back {
                    #expect(!trips.isTelling, "seed \(seed): both tell")
                    #expect(notices.pending.isEmpty, "seed \(seed): still booked though the iPhone is back")
                    break
                }
                t += 60
            }

            #expect(told[WatchTrips.leaveID] == nil, "seed \(seed): told to leave under way")
            for (i, ride) in j.rides.enumerated() {
                let count = told[WatchTrips.offID(i)] ?? 0
                #expect(count <= 1, "seed \(seed): ride \(i) told \(count) times")
                // (the iPhone told what was due before it went away)
                let due = max(ride.arr - WatchTripRules.soonS, ride.dep)
                if back == nil, let taken, due > last, ride.arr > taken {
                    #expect(count == 1, "seed \(seed): ride \(i) not told")
                } else if due <= last {
                    #expect(count == 0, "seed \(seed): ride \(i) told again")
                }
            }
            if back == nil { #expect(notices.pending.isEmpty, "seed \(seed): pending notices left") }
        }
    }

    // MARK: Attack 8 — A watch whose clock is wrong until an answer says so, and that is started again on the way: nothing is told twice, nothing is left out (250 seeds)

    @Test func attackAWrongClockAndARestart() throws {
        var rng = RNG(seed: 0xA77A_C008)
        let texts = WatchTexts()

        for trial in 0 ..< 250 {
            let seed = rng.next()
            var r = RNG(seed: seed)
            let anchor = pickAnchor(&r)
            // (nothing is asked for: the times stay as they are)
            let j = makeJourney(&r, id: "clock-\(trial)", base: anchor, forceAsk: false).planned
            let minutes = Int((j.arrive - anchor) / 60)
            /// How far the watch is ahead until it knows better (s).
            var error = r.chance(0.3) ? 0 : Double(r.int(1 ... 20)) * (r.chance(0.5) ? 60 : -60)
            let isAhead = error > 0
            /// From then on an answer is there. (Before that it may be started again.)
            let learns = error == 0 ? anchor : anchor + Double(r.int(1 ... max(1, minutes))) * 60
            var restart: Double? = r.chance(0.6) ? anchor + Double(r.int(0 ... max(0, minutes))) * 60 : nil
            if error != 0, let at = restart, at >= learns { restart = nil }

            var on = anchor - 50_000 // (when the watch was started)
            var trips = WatchTrips()
            _ = trips.start(j, isPhoneNear: false, now: anchor + error)
            // When watchOS lets each come, by the true time.
            var pending: [String: Double] = [:]
            var early: [String: Int] = [:], told: [String: Int] = [:]
            var hasLearned = false, learned = anchor, isThere = true

            var t = anchor
            while t <= j.arrive + WatchTripRules.arrivedS + 120 {
                func come(_ id: String) {
                    if hasLearned { told[id, default: 0] += 1 } else { early[id, default: 0] += 1 }
                }
                for (id, at) in pending where at <= t {
                    pending[id] = nil
                    come(id)
                }
                if let at = restart, at <= t {
                    (restart, on) = (nil, t - Double(r.int(20 ... 60)))
                    trips = try roundTrip(trips)
                } else if !hasLearned, t >= learns { (error, hasLearned, learned) = (0, true, t) }

                // As `TripStore.look` does it.
                let now = t + error, clock = now - (t - on)
                _ = trips.putRight(clock: clock)
                var orders = trips.rebook(clock: clock, now: now) ?? []
                trips.tidy(now: now)
                if learned == t { isThere = trips.own != nil }
                orders += trips.sync(texts, now: now, clock: clock)
                trips.stamp(steady: t - on)
                for order in orders {
                    switch order {
                    case .book(let n):
                        pending[n.id] = n.at > now ? t + n.at - now : nil
                        if n.at <= now { come(n.id) }
                    case .cancel(let id): pending[id] = nil
                    }
                }
                t += Double(r.int(20 ... 400))
            }

            for (id, count) in told { #expect(count == 1, "seed \(seed): \(id) told \(count) times") }
            for (id, count) in early {
                #expect(count == 1, "seed \(seed): \(id) told \(count) times by the wrong clock")
                // (what a clock that is ahead tells too soon comes again at the right time)
                #expect(isAhead || told[id] == nil, "seed \(seed): \(id) told again")
            }
            guard hasLearned, isThere else { continue }
            for (i, ride) in j.rides.enumerated() where max(ride.arr - WatchTripRules.soonS, ride.dep) > learned {
                #expect(told[WatchTrips.offID(i)] == 1, "seed \(seed): ride \(i) not told")
            }
            #expect(pending.isEmpty, "seed \(seed): pending notices left")
        }
    }

    private func buildTripProto(
        name: String, category: String, mode: UInt64, headsign: String, cancelled: Bool,
        fromStation: String, fromLabel: String, fromPlanned: String, dep: UInt64, aimedDep: UInt64, fromSkipped: Bool,
        toStation: String, arr: UInt64, aimedArr: UInt64, toSkipped: Bool, live: Bool
    ) -> [UInt8] {
        func putVarint(_ value: UInt64, into out: inout [UInt8]) {
            var v = value
            while v >= 0x80 { out.append(UInt8(v & 0x7F) | 0x80); v >>= 7 }
            out.append(UInt8(v))
        }
        func fieldVarint(_ field: Int, _ value: UInt64, into out: inout [UInt8]) {
            putVarint(UInt64(field << 3), into: &out)
            putVarint(value, into: &out)
        }
        func fieldBytes(_ field: Int, _ payload: [UInt8], into out: inout [UInt8]) {
            putVarint(UInt64(field << 3 | 2), into: &out)
            putVarint(UInt64(payload.count), into: &out)
            out += payload
        }
        func fieldString(_ field: Int, _ s: String, into out: inout [UInt8]) {
            fieldBytes(field, Array(s.utf8), into: &out)
        }

        var line: [UInt8] = []
        fieldString(1, name, into: &line)
        fieldString(2, category, into: &line)
        fieldVarint(3, mode, into: &line)
        fieldString(4, "SBB", into: &line)

        func call(
            seq: UInt64,
            station: String,
            label: String,
            planned: String,
            arr: UInt64?,
            dep: UInt64?,
            aimedArr: UInt64?,
            aimedDep: UInt64?,
            skipped: Bool
        ) -> [UInt8] {
            var q: [UInt8] = []
            fieldString(4, station, into: &q)
            if !label.isEmpty { fieldString(5, label, into: &q) }
            var c: [UInt8] = []
            fieldVarint(1, seq, into: &c)
            fieldBytes(2, q, into: &c)
            if let arr { fieldVarint(3, arr, into: &c) }
            if let dep { fieldVarint(4, dep, into: &c) }
            if let aimedArr { fieldVarint(5, aimedArr, into: &c) }
            if let aimedDep { fieldVarint(6, aimedDep, into: &c) }
            if !planned.isEmpty { fieldString(7, planned, into: &c) }
            if skipped { fieldVarint(8, 1, into: &c) }
            if live { fieldVarint(10, 1, into: &c) }
            return c
        }

        var trip: [UInt8] = []
        fieldBytes(3, line, into: &trip)
        fieldString(4, headsign, into: &trip)
        fieldBytes(
            6,
            call(seq: 1, station: fromStation, label: fromLabel, planned: fromPlanned, arr: nil, dep: dep,
                 aimedArr: nil,
                 aimedDep: aimedDep, skipped: fromSkipped),
            into: &trip
        )
        fieldBytes(
            6,
            call(seq: 2, station: toStation, label: "1", planned: "", arr: arr, dep: nil, aimedArr: aimedArr,
                 aimedDep: nil, skipped: toSkipped),
            into: &trip
        )
        if cancelled { fieldVarint(12, 1, into: &trip) }
        fieldVarint(17, 1, into: &trip)
        fieldVarint(18, 2, into: &trip)
        return trip
    }

    // MARK: Named regression cases (each proves a real fault found by the attack)

    /// Fault 1: With `before == 0`, falling back from the iPhone's "Get on" (`step = 1`) jumped straight to "Get off" BEFORE the train departed.
    /// (Surfaced by seed 9484618768527857657.)
    @Test func zeroWalkFallbackDoesNotJumpToGetOffBeforeDeparture() throws {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let j = OutsideJourney(
            id: OutsideJourney.followed,
            rides: [OutsideJourney.Ride(
                label: "IC 6", category: "IC", number: "6", operator: "SBB", toward: "Basel SBB",
                from: "Olten", to: "Basel SBB", dep: base + 20 * 60, arr: base + 47 * 60,
                platform: "11", ask: "st:IC6"
            )],
            before: 0, after: 0, destination: "Basel SBB", day: "", asOf: base
        )
        let w = makePhoneWord(
            journey: j,
            texts: texts,
            truthTime: base + 5 * 60,
            phoneClockOffset: 0,
            since: base,
            mode: 0
        )
        var t = WatchTrips()
        _ = t.hear(WatchNews(at: base + 5 * 60, state: .none, words: .own, journeys: [j], trip: w), now: base + 5 * 60)
        let s = try #require(t.shown(texts, now: base + 8 * 60))
        #expect(!s.isPhones)
        #expect(s.now.clock == .departure && s.now.verb == texts.words.getOn, "jumped to \(s.now.title)")
        #expect(s.now.until == Date(timeIntervalSince1970: base + 20 * 60))
    }

    /// Fault 2: Falling back after the iPhone already said "Get off now" (`.getOff`) reverted backwards to plain "Get off" (`.ride`) without new data.
    /// (Surfaced by seeds 7493268904800539020, 16389003380585121009, 8789015796332988628.)
    @Test func getOffNowNeverRevertsToPlainRideOnFallback() throws {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let j = OutsideJourney(
            id: OutsideJourney.followed,
            rides: [OutsideJourney.Ride(
                label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                from: "Münchenbuchsee", to: "Bern", dep: base + 10 * 60, arr: base + 25 * 60,
                platform: "2", ask: "st:S3"
            )],
            before: 5 * 60, after: 5 * 60, destination: "Bern", day: "", asOf: base + 15 * 60
        )
        let w = makePhoneWord(
            journey: j,
            texts: texts,
            truthTime: base + 18 * 60,
            phoneClockOffset: 0,
            since: base,
            mode: 1
        )
        #expect(w.now.tone == .getOff)
        var t = WatchTrips()
        _ = t.hear(
            WatchNews(at: base + 18 * 60, state: .none, words: .own, journeys: [j], trip: w),
            now: base + 18 * 60
        )
        let s = try #require(t.shown(texts, now: base + 22 * 60 + 1))
        #expect(!s.isPhones)
        #expect(s.now.tone == .getOff && s.now.isNow == true, "reverted from getOff to \(s.now.tone)")
    }

    /// Fault 3: When an earlier ride is delayed past a later ride that the iPhone already placed the traveller on (`step = 4`), fallback jumped backwards to ride 0.
    @Test func earlierDelayedRideDoesNotPullTravellerBackFromLaterRide() throws {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let j = OutsideJourney(
            id: OutsideJourney.followed,
            rides: [
                OutsideJourney.Ride(
                    label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                    from: "Münchenbuchsee", to: "Bern", dep: base + 20 * 60, arr: base + 54 * 60,
                    lateArr: 20, platform: "2", ask: "st:S3"
                ),
                OutsideJourney.Ride(
                    label: "IC 8", category: "IC", number: "8", operator: "SBB", toward: "Zürich HB",
                    from: "Bern", to: "Zürich HB", dep: base + 43 * 60, arr: base + 99 * 60,
                    platform: "7", ask: "st:IC8"
                )
            ],
            before: 10 * 60, after: 6 * 60, destination: "Uster", day: "", asOf: base + 44 * 60
        )
        var n = TripNow(
            tone: .ride, symbol: "tram", title: "Get off at Zürich HB", verb: "Get off", place: "Zürich HB",
            until: Date(timeIntervalSince1970: base + 99 * 60), clock: .arrival, untilText: "13:39",
            start: Date(timeIntervalSince1970: base + 10 * 60), end: Date(timeIntervalSince1970: base + 105 * 60),
            arrival: "13:45"
        )
        n.asOf = Date(timeIntervalSince1970: base + 44 * 60)
        let w = WatchTrip(
            at: base + 44 * 60,
            now: n,
            words: WatchTripRules.words(texts, destination: "Uster"),
            since: base
        )
        var t = WatchTrips()
        _ = t.hear(
            WatchNews(at: base + 44 * 60, state: .none, words: .own, journeys: [j], trip: w),
            now: base + 44 * 60
        )
        let s = try #require(t.shown(texts, now: base + 49 * 60))
        #expect(!s.isPhones)
        #expect(s.now.place == "Zürich HB", "pulled back to \(s.now.place ?? "nil")")
        #expect(s.now.until == Date(timeIntervalSince1970: base + 99 * 60))
    }

    /// Fault 3b: A delay shrinking a change to 0 minutes (`r0.arr == r1.dep`) while waiting for `r1` (`step = 3`) must not jump straight to on-board `r1` before `r1.dep`.
    @Test func zeroMinuteChangeDoesNotJumpToOnBoardBeforeDeparture() {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let j = OutsideJourney(
            id: OutsideJourney.followed,
            rides: [
                OutsideJourney.Ride(
                    label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                    from: "Münchenbuchsee", to: "Bern", dep: base + 20 * 60, arr: base + 43 * 60,
                    lateArr: 9, platform: "2", ask: "st:S3"
                ),
                OutsideJourney.Ride(
                    label: "IC 8", category: "IC", number: "8", operator: "SBB", toward: "Zürich HB",
                    from: "Bern", to: "Zürich HB", dep: base + 43 * 60, arr: base + 99 * 60,
                    platform: "7", ask: "st:IC8"
                )
            ],
            before: 10 * 60, after: 0, destination: "Zürich HB", day: "", asOf: base + 35 * 60
        )
        let s = WatchTripRules.said(j, lost: nil, step: 3, texts, now: base + 36 * 60)
        #expect(s.clock == .departure && s.verb == texts.words.change)
        #expect(s.until == Date(timeIntervalSince1970: base + 43 * 60))
    }

    /// Fault 4: An earlier irrelevant ride trouble hid a real cancellation on a later ride.
    @Test func earlierIrrelevantTroubleDoesNotHideLaterCancellation() {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let j = OutsideJourney(
            id: OutsideJourney.followed,
            rides: [
                OutsideJourney.Ride(
                    label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                    from: "Münchenbuchsee", to: "Bern", dep: base + 20 * 60, arr: base + 34 * 60,
                    platform: "2", trouble: .cancelled, ask: "st:S3"
                ),
                OutsideJourney.Ride(
                    label: "IC 8", category: "IC", number: "8", operator: "SBB", toward: "Zürich HB",
                    from: "Bern", to: "Zürich HB", dep: base + 43 * 60, arr: base + 99 * 60,
                    platform: "7", trouble: .cancelled, ask: "st:IC8"
                )
            ],
            before: 10 * 60, after: 6 * 60, destination: "Uster", day: "", asOf: base + 15 * 60
        )
        let bad = WatchTripRules.trouble(j, lost: 0, step: 3, now: base + 19 * 60)
        #expect(bad?.ride == 1, "ride 1 cancellation was hidden by ride 0!")
        let s = WatchTripRules.said(j, lost: 0, step: 3, texts, now: base + 19 * 60)
        #expect(s.tone == .trouble && s.title == OutsideWords.fill(texts.words.isOff, "IC 8"), "got \(s.title)")
    }

    /// Fault 5: Taking over an iPhone trip while far (`isSame && !isPhoneNear`) left BOTH `own` and `phones` set, resurrecting the finished trip on `tidy`.
    /// Also verify that ending a taken-over trip on the watch still tells the iPhone to end it.
    @Test func takingOverPhoneTripNeverResurrectsAfterTidy() {
        let texts = WatchTexts()
        let base = Self.winterNoon
        var j = OutsideJourney(
            id: OutsideJourney.followed,
            rides: [OutsideJourney.Ride(
                label: "IC 6", category: "IC", number: "6", operator: "SBB", toward: "Basel SBB",
                from: "Olten", to: "Basel SBB", dep: base + 20 * 60, arr: base + 47 * 60,
                platform: "11", ask: "st:IC6"
            )],
            before: 5 * 60, after: 0, destination: "Basel SBB", day: "", asOf: base
        )
        let w = makePhoneWord(journey: j, texts: texts, truthTime: base, phoneClockOffset: 0, since: base, mode: 0)
        var t = WatchTrips()
        _ = t.hear(WatchNews(at: base, state: .none, words: .own, journeys: [j], trip: w), now: base)
        _ = t.start(j, isPhoneNear: false, now: base + 60)
        #expect(t.own != nil && t.phones == nil, "both own and phones set simultaneously")
        // Ending a taken-over trip tells the iPhone to end it too
        var copy = t
        #expect(copy.end(now: base + 120) == true && copy.ended?.destination == "Basel SBB")
        // Finishing cleanly never resurrects the old phone trip
        j.asOf = base + 45 * 60
        t.took(OutsideHeard(rides: j.rides, at: base + 45 * 60, tried: base + 45 * 60))
        t.tidy(now: base + 58 * 60)
        #expect(t.own == nil && t.phones == nil)
        #expect(t.shown(texts, now: base + 58 * 60) == nil, "zombie phone trip resurrected after tidy!")
    }

    /// Fault 6: `asksPhone` kept returning true forever after a phone trip ended, and `asking` asked the engine after iPhone said `.arrived`.
    /// (Surfaced by seeds 2475011914660041380 and 9202783822708204971.)
    @Test func neverAsksPhoneOrEngineAfterTripEnds() {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let j = OutsideJourney(
            id: OutsideJourney.followed,
            rides: [OutsideJourney.Ride(
                label: "IC 6", category: "IC", number: "6", operator: "SBB", toward: "Basel SBB",
                from: "Olten", to: "Basel SBB", dep: base + 20 * 60, arr: base + 47 * 60,
                platform: "11", ask: "st:IC6"
            )],
            before: 5 * 60, after: 0, destination: "Basel SBB", day: "", asOf: base
        )
        let w = makePhoneWord(
            journey: j,
            texts: texts,
            truthTime: base + 30 * 60,
            phoneClockOffset: 0,
            since: base,
            mode: 0
        )
        var t = WatchTrips()
        _ = t.hear(
            WatchNews(at: base + 30 * 60, state: .none, words: .own, journeys: [j], trip: w),
            now: base + 30 * 60
        )
        let longAfter = base + 120 * 60
        #expect(t.shown(texts, now: longAfter) == nil)
        #expect(!t.asksPhone(last: 0, now: longAfter), "asksPhone still true after trip expired!")
    }

    /// Fault 7: Stale / never-fetched data shown as fresh, and kept letters getting younger on restart.
    /// (Surfaced by seeds 17515195596016569348 and 3810220143285484992.)
    @Test func neverClaimsStaleOrUnknownDataIsFresh() throws {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let noLive = OutsideJourney(
            id: "a",
            rides: [OutsideJourney.Ride(
                label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                from: "Münchenbuchsee", to: "Bern", dep: base + 20 * 60, arr: base + 34 * 60,
                platform: "2", ask: "st:S3"
            )],
            before: 10 * 60, after: 0, destination: "Bern", day: "", asOf: nil
        )
        var own = WatchTrips()
        _ = own.start(noLive, isPhoneNear: false, now: base)
        #expect(own.shown(texts, now: base)?.isStale == true, "journey with asOf==nil shown as fresh!")

        var oldJ = noLive
        oldJ.id = OutsideJourney.followed
        oldJ.asOf = base - 80 * 60
        let w = makePhoneWord(
            journey: oldJ,
            texts: texts,
            truthTime: base + 12 * 60,
            phoneClockOffset: 0,
            since: base - 80 * 60,
            mode: 0
        )
        var ph = WatchTrips()
        _ = ph.hear(
            WatchNews(at: base + 12 * 60, state: .none, words: .own, journeys: [oldJ], trip: w),
            now: base + 12 * 60
        )
        let fallback = try #require(ph.shown(texts, now: base + 15 * 60))
        #expect(!fallback.isPhones)
        #expect(fallback.isStale == true, "80-minute-old journey shown as fresh on fallback!")

        var futureJ = noLive
        futureJ.id = OutsideJourney.followed
        futureJ.asOf = base
        let futureW = makePhoneWord(
            journey: futureJ,
            texts: texts,
            truthTime: base,
            phoneClockOffset: 10 * 60,
            since: base,
            mode: 0
        )
        let keptNews = WatchNews(at: base + 10 * 60, state: .none, words: .own, journeys: [futureJ], trip: futureW)
        var r = WatchTrips()
        _ = r.hear(keptNews, now: base)
        r = try roundTrip(r)
        _ = r.hear(keptNews, now: base + 11 * 60)
        let afterRestart = try #require(r.shown(texts, now: base + 11 * 60))
        #expect(afterRestart.isStale == true, "11-minute-old kept letter became fresh after restart!")
    }

    /// Fault 8: Over the summer-time (23 h) and winter-time (25 h) day changes, `SwissMidnight` / `turns` missed the midnight where `day` flips to "Tomorrow".
    @Test func dstMidnightsAreFoundByTurns() throws {
        let texts = WatchTexts()
        // Spring forward: leaving Mon 30 Mar 2026 00:30 CEST (day after 23-hour Sun 29 Mar)
        var dc = DateComponents(year: 2026, month: 3, day: 30, hour: 0, minute: 30)
        dc.timeZone = TimeZone(identifier: "Europe/Zurich")
        let monLeave = try #require(SwissMidnight.calendar.date(from: dc)).timeIntervalSince1970
        let j = OutsideJourney(
            id: "dst",
            rides: [OutsideJourney.Ride(
                label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                from: "Münchenbuchsee", to: "Bern", dep: monLeave + 600, arr: monLeave + 1800,
                platform: "2", ask: "st:S3"
            )],
            before: 600, after: 0, destination: "Bern", day: "Mon 30 Mar", asOf: monLeave - 30 * 3600
        )
        let sat23 = Self.dstSpringSat23
        var t = WatchTrips()
        _ = t.start(j, isPhoneNear: false, now: sat23)
        let next = try #require(t.turn(after: sat23))
        let sun00 = sat23 + 3600
        #expect(next <= sun00, "DST spring-forward midnight \(sun00) missed! next turn was \(next)")
        #expect(t.shown(texts, now: sat23 + 1)?.now.day == "Mon 30 Mar")
        #expect(t.shown(texts, now: sun00 + 1)?.now.day == texts.words.tomorrow)

        // Fall back: leaving Sun 25 Oct 2026 23:30 CET (end of 25-hour Sun 25 Oct)
        var dc2 = DateComponents(year: 2026, month: 10, day: 25, hour: 23, minute: 30)
        dc2.timeZone = TimeZone(identifier: "Europe/Zurich")
        let sunLeave = try #require(SwissMidnight.calendar.date(from: dc2)).timeIntervalSince1970
        let j2 = OutsideJourney(
            id: "dst2",
            rides: [OutsideJourney.Ride(
                label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                from: "Münchenbuchsee", to: "Bern", dep: sunLeave + 600, arr: sunLeave + 1800,
                platform: "2", ask: "st:S3"
            )],
            before: 600, after: 0, destination: "Bern", day: "Sun 25 Oct", asOf: sunLeave - 30 * 3600
        )
        let fri23 = Self.dstFallSat23 - 24 * 3600
        var t2 = WatchTrips()
        _ = t2.start(j2, isPhoneNear: false, now: fri23)
        let next2 = try #require(t2.turn(after: fri23))
        let sat00 = fri23 + 3600
        #expect(next2 <= sat00, "DST fall-back midnight \(sat00) missed! next turn was \(next2)")
        #expect(t2.shown(texts, now: fri23 + 1)?.now.day == "Sun 25 Oct")
        #expect(t2.shown(texts, now: sat00 + 1)?.now.day == texts.words.tomorrow)
    }

    /// Fault 9: Delay bouncing +6 min -> +1 min after `trip.off.0` already fired caused a duplicate reminder for the same arrival.
    @Test func delayBounceDoesNotDoubleRemind() {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let j = OutsideJourney(
            id: "b",
            rides: [OutsideJourney.Ride(
                label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                from: "Münchenbuchsee", to: "Bern", dep: base + 20 * 60, arr: base + 34 * 60,
                platform: "2", ask: "st:S3"
            )],
            before: 10 * 60, after: 0, destination: "Bern", day: "", asOf: base
        )
        var t = WatchTrips()
        _ = t.start(j, isPhoneNear: false, now: base)
        _ = t.sync(texts, now: base)
        var delayed = j
        delayed.rides[0].arr = base + 40 * 60
        t.took(OutsideHeard(rides: delayed.rides, at: base + 33 * 60, tried: base + 33 * 60))
        let rebooked = t.sync(texts, now: base + 33 * 60)
        #expect(rebooked.contains { if case .book(let n) = $0 { n.id == "trip.off.0" } else { false } })
        var shrunk = j
        shrunk.rides[0].arr = base + 35 * 60
        t.took(OutsideHeard(rides: shrunk.rides, at: base + 33.5 * 60, tried: base + 33.5 * 60))
        let afterShrink = t.sync(texts, now: base + 33.5 * 60)
        let bookedAgain = afterShrink.contains { if case .book(let n) = $0 { n.id == "trip.off.0" } else { false } }
        #expect(!bookedAgain, "delay bounce fired trip.off.0 a second time!")
        #expect(afterShrink.contains(.cancel("trip.off.0")))
    }

    /// Fault 10: Trouble clearing inside the 60s/90s lead window silently dropped a reminder that had never fired yet.
    @Test func clearedTroubleInsideLeadWindowStillRemindsBeforeMoment() {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let j = OutsideJourney(
            id: "c",
            rides: [OutsideJourney.Ride(
                label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                from: "Münchenbuchsee", to: "Bern", dep: base + 20 * 60, arr: base + 34 * 60,
                platform: "2", ask: "st:S3"
            )],
            before: 10 * 60, after: 0, destination: "Bern", day: "", asOf: base
        )
        var t = WatchTrips()
        _ = t.start(j, isPhoneNear: false, now: base)
        _ = t.sync(texts, now: base)
        var off = j
        off.rides[0].trouble = .cancelled
        t.took(OutsideHeard(rides: off.rides, at: base + 5 * 60, tried: base + 5 * 60))
        _ = t.sync(texts, now: base + 5 * 60)
        var runs = j
        runs.rides[0].isLive = true
        t.took(OutsideHeard(rides: runs.rides, at: base + 9.5 * 60, tried: base + 9.5 * 60))
        let orders = t.sync(texts, now: base + 9.5 * 60)
        let hasLeave = orders
            .contains {
                if case .book(let n) = $0 { n.id == WatchTrips.leaveID && n.at == base + 9.5 * 60 } else { false }
            }
        #expect(hasLeave, "trip.leave was lost when trouble cleared 30 s before leave!")
    }

    /// Fault 11: Missed connection whose train departs 1 min later re-fired `.trouble` repeatedly for the same missed change.
    @Test func shiftingMissedTrainDoesNotRepeatTroubleAlert() {
        let texts = WatchTexts()
        let base = Self.winterNoon
        var j = OutsideJourney(
            id: "m",
            rides: [
                OutsideJourney.Ride(
                    label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                    from: "Münchenbuchsee", to: "Bern", dep: base + 20 * 60, arr: base + 46 * 60,
                    lateArr: 12, platform: "2", ask: "st:S3"
                ),
                OutsideJourney.Ride(
                    label: "IC 8", category: "IC", number: "8", operator: "SBB", toward: "Zürich HB",
                    from: "Bern", to: "Zürich HB", dep: base + 43 * 60, arr: base + 99 * 60,
                    platform: "7", ask: "st:IC8"
                )
            ],
            before: 10 * 60, after: 0, destination: "Zürich HB", day: "", asOf: base + 22 * 60
        )
        var t = WatchTrips()
        _ = t.start(j, isPhoneNear: false, now: base + 22 * 60)
        let first = t.sync(texts, now: base + 22 * 60)
        #expect(first.contains { if case .book(let n) = $0 { n.kind == .trouble } else { false } })
        j.rides[1].dep = base + 44 * 60
        t.took(OutsideHeard(rides: j.rides, at: base + 23 * 60, tried: base + 23 * 60))
        let second = t.sync(texts, now: base + 23 * 60)
        #expect(
            !second.contains { if case .book(let n) = $0 { n.kind == .trouble } else { false } },
            "trouble repeated for the same missed change!"
        )
    }

    /// Fault 12: `turn(after:)` missed `asksPhone` on a `.trouble` word, and `nextAsk` missed a nearer departure when ride 0 was delayed past ride 1.
    @Test func troubleAsksPhoneTurnAndDelayedNearestAsk() throws {
        let texts = WatchTexts()
        let base = Self.winterNoon
        var j = OutsideJourney(
            id: OutsideJourney.followed,
            rides: [
                OutsideJourney.Ride(
                    label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                    from: "Münchenbuchsee", to: "Bern", dep: base + 40 * 60, arr: base + 54 * 60,
                    platform: "2", ask: "st:S3"
                ),
                OutsideJourney.Ride(
                    label: "IC 8", category: "IC", number: "8", operator: "SBB", toward: "Zürich HB",
                    from: "Bern", to: "Zürich HB", dep: base + 43 * 60, arr: base + 99 * 60,
                    platform: "7", ask: "st:IC8"
                )
            ],
            before: 10 * 60, after: 0, destination: "Zürich HB", day: "", asOf: base + 41 * 60
        )
        var own = WatchTrips()
        _ = own.start(j, isPhoneNear: false, now: base + 41 * 60)
        let ask = try #require(own.nextAsk(.init(last: base + 41 * 60), .front, now: base + 41 * 60))
        #expect(ask == base + 41 * 60 + 30)

        j.rides[0].dep = base + 20 * 60
        j.rides[0].arr = base + 34 * 60
        j.asOf = base
        let troubleWord = WatchTrip(
            at: base,
            now: TripNow(
                tone: .trouble, symbol: "exclamationmark.triangle", title: "S3 is cancelled",
                start: Date(timeIntervalSince1970: base + 10 * 60),
                end: Date(timeIntervalSince1970: base + 99 * 60), arrival: "13:39"
            ),
            words: WatchTripRules.words(texts, destination: "Zürich HB"),
            since: base
        )
        var ph = WatchTrips()
        _ = ph.hear(WatchNews(at: base, state: .none, words: .own, journeys: [j], trip: troubleWord), now: base)
        let next = try #require(ph.turn(after: base))
        #expect(next <= base + WatchTripRules.oldS - WatchTripRules.askPhoneS)
    }

    /// Fault 13: Change that becomes impossible (r0 delayed past r1) and possible again (r1 delayed or r0 recovers) restores both guidance and notices cleanly.
    @Test func impossibleChangeBecomingPossibleAgainRestoresGuidanceAndNotices() {
        let texts = WatchTexts()
        let base = Self.winterNoon
        var j = OutsideJourney(
            id: "rec",
            rides: [
                OutsideJourney.Ride(
                    label: "S3", category: "S", number: "3", operator: "SBB", toward: "Bern",
                    from: "Münchenbuchsee", to: "Bern", dep: base + 20 * 60, arr: base + 34 * 60,
                    platform: "2", ask: "st:S3"
                ),
                OutsideJourney.Ride(
                    label: "IC 8", category: "IC", number: "8", operator: "SBB", toward: "Zürich HB",
                    from: "Bern", to: "Zürich HB", dep: base + 43 * 60, arr: base + 99 * 60,
                    platform: "7", ask: "st:IC8"
                )
            ],
            before: 10 * 60, after: 0, destination: "Zürich HB", day: "", asOf: base
        )
        var t = WatchTrips()
        _ = t.start(j, isPhoneNear: false, now: base)
        _ = t.sync(texts, now: base)

        // Becomes impossible at base + 22: S3 arrives 12:46, IC 8 leaves 12:43
        j.rides[0].arr = base + 46 * 60
        t.took(OutsideHeard(rides: j.rides, at: base + 22 * 60, tried: base + 22 * 60))
        let badOrders = t.sync(texts, now: base + 22 * 60)
        #expect(t.shown(texts, now: base + 22 * 60)?.now.tone == .trouble)
        #expect(badOrders.contains(.cancel("trip.off.1")))

        // Becomes possible again at base + 25: IC 8 delayed to 12:50
        j.rides[1].dep = base + 50 * 60
        j.rides[1].arr = base + 106 * 60
        t.took(OutsideHeard(rides: j.rides, at: base + 25 * 60, tried: base + 25 * 60))
        let goodOrders = t.sync(texts, now: base + 25 * 60)
        #expect(t.shown(texts, now: base + 25 * 60)?.now.tone == .ride)
        #expect(goodOrders.contains(.cancel(WatchTrips.troubleID)))
        #expect(goodOrders
            .contains { if case .book(let n) = $0 { n.id == "trip.off.1" && n.at == base + 104.5 * 60 } else { false }
            })
    }

    /// Fault 14: Malformed followed journey with empty `rides` in `WatchNews` must never crash `hear` or `shown`.
    @Test func emptyRidesJourneyFromPhoneDoesNotCrash() {
        let texts = WatchTexts()
        let base = Self.winterNoon
        let bad = OutsideJourney(id: OutsideJourney.followed, rides: [], destination: "Bern", day: "", asOf: base)
        var t = WatchTrips()
        _ = t.hear(WatchNews(at: base, state: .none, words: .own, journeys: [bad], trip: nil), now: base)
        #expect(t.shown(texts, now: base) == nil)
    }
}
