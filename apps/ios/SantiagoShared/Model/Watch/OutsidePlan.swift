import Foundation

/// Engine/Plan as the watch asks it: the next ways from here to a place, read as `OutsideTrip` reads a ride, without the app's generated messages. Each is an
/// `OutsideJourney`, so that what it says and how its live times are asked for is written once. What is said of a journey is the engine's word, and every time
/// is worked out as the iPhone's `JourneyTimeline` does: OutsidePlanTests compares the two.
nonisolated enum OutsidePlan {
    /// The engine's choice, as the iPhone's `PlanResult` has it.
    struct Answer: Equatable, Sendable {
        /// In the engine's order: by departure, not the best one first.
        var ways: [OutsideJourney] = []
        /// On foot all the way, where that is near enough.
        var walk: Walk?
        /// The id of the one to show first; nil: the walk, or there is no way at all.
        var best: String?
        /// false: there is no live data at all at the moment, and all of it is by the timetable.
        var isLive = true

        /// The engine knows no way there.
        var isEmpty: Bool { ways.isEmpty && walk == nil }
    }

    /// Times are Unix seconds. It does not leave: who sets out later is there later.
    struct Walk: Codable, Hashable, Sendable {
        var leave: Double
        var arrive: Double
        var metres: Int
    }

    /// - Parameters:
    ///   - from: where one is, or a station (it has an id)
    ///   - name: what the place is called
    ///   - options: the engine's `PlanOptions` as the iPhone sends them (`WatchNews.options`)
    ///   - lessOutside: the iPhone's setting "Less outside"
    ///   - time: when to leave (Unix seconds); nil: now
    ///   - now: when the answer's live times are of, by the timetable's clock
    static func load(
        from: WatchSpot,
        to: WatchSpot,
        name: String,
        options: Data,
        lessOutside: Bool = false,
        time: Double? = nil,
        engine: String,
        now: () -> Double = { Date().timeIntervalSince1970 + OutsideStore.shared.clockError },
        send: (URLRequest) async throws -> (Data, URLResponse) = WatchAsks.send
    ) async throws -> Answer {
        // (a stop that is no part of a station has another id there than the one it is known by here: `OutsideStop.stations`. Where it is is right in any case.)
        let byPlace = (from: from.withoutStation, to: to.withoutStation)
        for ends in [(from: from, to: to)] + (station(from) == nil && station(to) == nil ? [] : [byPlace]) {
            let message = request(
                from: ends.from, to: ends.to, options: options, lessOutside: lessOutside, time: time
            )
            guard let request = OutsideBoard.request("Plan", message, engine: engine)
            else { throw OutsideBoardError.noAnswer("no address") }
            let (data, response) = try await send(request)
            let plan: ArraySlice<UInt8>
            // (its word for a place that it does not know is the one for a place it has no way to)
            do { plan = try OutsideBoard.message(data, response) } catch OutsideBoardError.unknownStop { continue }
            return try answer(plan, name: name, now: now())
        }
        return Answer()
    }
    /// Its id, where it is a station that can be asked for by it.
    private static func station(_ s: WatchSpot) -> String? {
        s.station.flatMap { $0.hasPrefix("st:") ? $0 : nil }
    }

    // MARK: What is asked

    /// PlanRequest: from 1, to 3, time 4, options 6, choose 9 (less_outside 1). As the app's `JourneyPlanning.request`: from a position to a position, and to a
    /// station by its id; from one station to another by their ids alone, to the platform.
    static func request(from: WatchSpot, to: WatchSpot, options: Data, lessOutside: Bool = false,
                        time: Double? = nil) -> PbWriter
    {
        let goal = station(to), start = goal == nil ? nil : station(from)
        var r = PbWriter(), choose = PbWriter()
        r.message(1, start.map { place(id: $0, isExact: true) } ?? place(from))
        r.message(3, start == nil ? place(to, id: goal) : place(id: goal))
        if let time { r.varint(4, UInt64(within(time, 0, Double(UInt32.max)))) }
        if !options.isEmpty { r.message(6, options) }
        if lessOutside { choose.varint(1, 1) }
        r.message(9, choose) // (also empty: the engine then picks and orders the list)
        return r
    }

    /// PlaceRef: id 1, pos 2 (lat_e7 1, lon_e7 2), exact 5.
    private static func place(_ s: WatchSpot? = nil, id: String? = nil, isExact: Bool = false) -> PbWriter {
        var p = PbWriter()
        if let id { p.string(1, id) }
        if let s {
            var pos = PbWriter()
            pos.fixed(1, e7(s.latitude))
            pos.fixed(2, e7(s.longitude))
            p.message(2, pos)
        }
        if isExact { p.varint(5, 1) }
        return p
    }
    private static func e7(_ degrees: Double) -> Int32 {
        Int32(within(degrees * 1e7, Double(Int32.min), Double(Int32.max)))
    }
    /// A whole number that the message can say, whatever it is.
    private static func within(_ v: Double, _ least: Double, _ most: Double) -> Double {
        v.isNaN ? 0 : min(max(v.rounded(), least), most)
    }

    // MARK: What it answers

    /// PlanResponse: journeys 3, walk_only 4, realtime 8, choice 9 (offers 1 with their id 1, best 2). Of the journeys those that the engine offers, in its order.
    static func answer(_ bytes: ArraySlice<UInt8>, name: String, now: Double) throws -> Answer {
        var r = PbReader(bytes), found: [String: Found] = [:], foot: Found?, offers: [String] = [], best = "",
            isLive = false
        while let f = try r.next() {
            switch f.number {
            case 3:
                let j = try Found(f.message())
                if found[j.id] == nil, j.isWhole { found[j.id] = j }
            case 4: foot = try Found(f.message())
            case 8: isLive = f.varint != 0
            case 9:
                var c = try f.message()
                while let g = try c.next() {
                    if g.number == 2 { best = try g.string() }
                    guard g.number == 1 else { continue }
                    var offer = try g.message()
                    while let h = try offer.next() { if h.number == 1 { offers.append(try h.string()) } }
                }
            default: break
            }
        }
        var out = Answer()
        // (it offers nothing, or nothing that is all there, as `JourneyPlanning.chosen` has it)
        guard !best.isEmpty, found[best] != nil || (foot?.id == best && foot?.isWhole == true) else { return out }
        out.isLive = isLive
        // (each once, whatever the list says)
        for id in offers {
            guard let way = found.removeValue(forKey: id)?.way(to: name, asOf: isLive ? now : nil) else { continue }
            out.ways.append(way)
        }
        if let foot, foot.isWhole { out.walk = foot.walk }
        if out.ways.contains(where: { $0.id == best }) { out.best = best }
        return out
    }
}

nonisolated extension WatchSpot {
    /// Where it is alone.
    var withoutStation: WatchSpot {
        WatchSpot(latitude: latitude, longitude: longitude)
    }
}

// MARK: - A journey

nonisolated private extension OutsidePlan {
    /// StopCall: quay 2 (station_id 3, station_name 4, label 5, sectors 6), arr 3, dep 4, aimed_arr 5, aimed_dep 6, live 10.
    struct Call {
        var station = "", name = "", label = "", sectors = "", arr: UInt32?, dep: UInt32?, aimedArr: UInt32?,
            aimedDep: UInt32?, isLive = false, hasQuay = false

        init(_ message: PbReader) throws {
            var r = message
            while let f = try r.next() {
                switch f.number {
                case 2:
                    var q = try f.message()
                    hasQuay = true
                    while let g = try q.next() {
                        switch g.number {
                        case 3: station = try g.string()
                        case 4: name = try g.string()
                        case 5: label = try g.string()
                        case 6: sectors = try g.string()
                        default: break
                        }
                    }
                case 3: arr = f.uint32
                case 4: dep = f.uint32
                case 5: aimedArr = f.uint32
                case 6: aimedDep = f.uint32
                case 10: isLive = f.varint != 0
                default: break
                }
            }
        }

        /// "7" of "7AB", also where the sectors stand apart; as `QuayInfo` has it.
        var platform: String {
            OutsidePlan.number(of: label + sectors) ?? label
        }
        func late(_ expected: UInt32?, _ aimed: UInt32?) -> Int {
            guard isLive, let expected, let aimed else { return 0 }
            return max(0, OutsideClock.delay(expected, aimed))
        }
        /// It can stand in a ride's name, which is asked for as "station|departure|station|line".
        var isNameable: Bool { station.hasPrefix("st:") && !station.contains { $0 == "|" || $0.isWhitespace } }
    }

    /// The number of a platform with sectors ("7A-D"); nil for any other label.
    static func number(of label: String) -> String? {
        let number = label.prefix(while: \.isNumber), rest = label.dropFirst(number.count).filter { $0 != " " }
        return !number.isEmpty && !rest.isEmpty && rest.allSatisfy { $0.isLetter || $0 == "-" } ? String(number) : nil
    }

    /// RideLeg: line 1 (name 1, category 2, mode 3, operator 4), headsign 2, from 6, to 7, stay_on_board 13.
    struct Ride {
        var name = "", own = "", mode: UInt64 = 0, op = "", headsign = "", from: Call?, to: Call?, isStay = false
        /// Its legs: more than one where the vehicle goes on as another trip and one stays on board. The first one's place in the journey names it.
        var legs = 1, first = 0

        init(_ message: PbReader) throws {
            var r = message
            while let f = try r.next() {
                switch f.number {
                case 1:
                    var l = try f.message()
                    while let g = try l.next() {
                        switch g.number {
                        case 1: name = try g.string()
                        case 2: own = try g.string()
                        case 3: mode = g.varint
                        case 4: op = try g.string()
                        default: break
                        }
                    }
                case 2: headsign = try f.string()
                case 6: from = try Call(f.message())
                case 7: to = try Call(f.message())
                case 13: isStay = f.varint != 0
                default: break
                }
            }
        }
    }

    /// Walk: kind 1, dep 4, arr 5, duration_s 6, distance_m 7, steps 23, door 24.
    struct Foot {
        var dep: UInt32 = 0, arr: UInt32 = 0, seconds: Int32 = 0, metres: UInt32 = 0, isTransfer = false,
            hasSteps = false,
            hasDoor = false
        static let transfer: UInt64 = 2

        init(_ message: PbReader) throws {
            var r = message
            while let f = try r.next() {
                switch f.number {
                case 1: isTransfer = f.varint == Self.transfer
                case 4: dep = f.uint32
                case 5: arr = f.uint32
                case 6: seconds = f.int32
                case 7: metres = f.uint32
                case 23: hasSteps = true
                case 24: hasDoor = true
                default: break
                }
            }
        }
        /// A change at the very same point takes no walk.
        var isNone: Bool { isTransfer && metres == 0 && seconds == 0 && !hasSteps }
        /// As it is shown: one with a way to go is not "0 min".
        var minutes: Int { Int((Double(metres >= 10 ? max(30, seconds) : seconds) / 60).rounded()) }
    }

    /// SaidRide: first_leg 1, cancelled 3, board 4, alight 5 (SaidStop: left_out 1, moved_from 3).
    struct Said {
        var leg = 0, isCancelled = false, skipsFrom = false, skipsTo = false, planned: String?

        init(_ message: PbReader) throws {
            var r = message
            while let f = try r.next() {
                switch f.number {
                case 1: leg = Int(f.uint32)
                case 3: isCancelled = f.varint != 0
                case 4, 5:
                    var s = try f.message()
                    while let g = try s.next() {
                        if g.number == 1, f.number == 4 { skipsFrom = g.varint != 0 }
                        if g.number == 1, f.number == 5 { skipsTo = g.varint != 0 }
                        if g.number == 3, f.number == 4 { planned = try g.string() }
                    }
                default: break
                }
            }
        }
        var trouble: OutsideJourney.Ride.Trouble? { isCancelled ? .cancelled : skipsFrom ? .from : skipsTo ? .to : nil }
    }

    /// SaidChange: level 1, spare_s 2, station_walk 6 (StationWalk: spare_s 5, a `sint32`).
    struct Change {
        /// It takes longer than there is.
        var isMissed = false
        /// So many seconds longer, by the walk that its level goes by; nil: it does not say.
        var lacksS: Double?

        init(_ message: PbReader) throws {
            var r = message, spare: Int32 = 0, measured: Int32?
            while let f = try r.next() {
                switch f.number {
                case 1: isMissed = f.varint == 3
                case 2: spare = f.int32
                case 6:
                    var w = try f.message(), s: Int32 = 0
                    while let g = try w.next() {
                        if g.number == 5 { s = Int32(bitPattern: g.uint32 >> 1) ^ -Int32(bitPattern: g.uint32 & 1) }
                    }
                    measured = s
                default: break
                }
            }
            lacksS = OutsideJourney.Ride.lacksS(spare: measured ?? spare)
        }
    }

    /// Journey: id 1, dep 2, arr 3, legs 8 (ride 1, walk 2), said 11 (JourneySaid: leave 1, free_at 4, rides 6, changes 7).
    struct Found {
        var id = "", dep: UInt32 = 0, arr: UInt32 = 0
        /// Every part of it is there (`JourneyPlanning.isWhole`).
        var isWhole = false
        private var rides: [Ride] = []
        /// The walks before the first ride and after the last one. (Those between two rides are in the rides' times.)
        private var before: [Foot] = [], after: [Foot] = []
        private var leave: UInt32 = 0, freeAt: UInt32?, said: [Int: Said] = [:]
        /// From each ride to the next.
        private var changes: [Change] = []

        init(_ message: PbReader) throws {
            var r = message, legs = 0, whole = 0, isOpen = false
            while let f = try r.next() {
                switch f.number {
                case 1: id = try f.string()
                case 2: dep = f.uint32
                case 3: arr = f.uint32
                case 8:
                    var l = try f.message(), ride: Ride?, foot: Foot?
                    while let g = try l.next() {
                        if g.number == 1 { (ride, foot) = (try Ride(g.message()), nil) }
                        if g.number == 2 { (ride, foot) = (nil, try Foot(g.message())) }
                    }
                    if var ride {
                        if ride.from?.hasQuay == true, ride.to?.hasQuay == true { whole += 1 }
                        if ride.isStay, isOpen {
                            rides[rides.count - 1].to = ride.to
                            rides[rides.count - 1].legs += 1
                        } else { ride.first = legs; rides.append(ride) }
                        after = []
                    } else if let foot {
                        whole += 1
                        if !foot.isNone { if rides.isEmpty { before.append(foot) } else { after.append(foot) } }
                    }
                    isOpen = ride != nil
                    legs += 1
                case 11:
                    var s = try f.message()
                    while let g = try s.next() {
                        switch g.number {
                        case 1: leave = g.uint32
                        case 4: freeAt = g.uint32
                        case 6:
                            let ride = try Said(g.message())
                            if said[ride.leg] == nil { said[ride.leg] = ride }
                        case 7: changes.append(try Change(g.message()))
                        default: break
                        }
                    }
                default: break
                }
            }
            isWhole = legs > 0 && whole == legs
        }

        /// On foot all the way.
        var walk: Walk? {
            guard rides.isEmpty, let first = before.first, let last = before.last else { return nil }
            return Walk(leave: Double(first.dep), arrive: Double(first.dep) + Double(last.seconds),
                        metres: before.reduce(0) { $0 + Int($1.metres) })
        }

        /// It as the app tells it to its widgets (`OutsideJourney(followed:)`), to the minute; nil: it has no ride.
        func way(to destination: String, asOf: Double?) -> OutsideJourney? {
            func minute(_ s: Double) -> Double {
                (s / 60).rounded(.down) * 60
            }
            guard let one = rides.first, let last = rides.last else { return nil }
            // When to set out, by the engine's word. (Some steps along the platform are no walk.)
            var start = one.from?.dep.map(Double.init) ?? Double(dep), hasWalk = false
            if let walk = before.first, before.reduce(0, { $0 + $1.minutes }) > 0 {
                (start, hasWalk) = (Double(walk.dep), true)
                if said[one.first] != nil { start += Double(leave) - Double(dep) }
            }
            // When one is there: to the full minute after a walk, which begins once the ride has come, or its door opens.
            let there = last.to?.arr.map(Double.init)
            var end = there ?? timetabledEnd(last)
            if let walk = after.first, let foot = after.last,
               let from = (said[last.first] == nil ? nil : freeAt.map(Double.init)) ?? there.map({ max(
                   $0,
                   Double(walk.dep)
               ) }),
               foot.hasDoor || there.map({ Double(walk.dep) > $0 }) == true || after.reduce(0, { $0 + $1.minutes }) > 0
            { end = ((from + Double(foot.seconds)) / 60).rounded() * 60 }
            var shown = rides.map { r in ride(r, start: minute(start), end: minute(end)) }
            // (as `Journey.saidChange`: nothing where it says nothing of one of the two rides)
            for (i, change) in zip(rides.indices.dropFirst(), changes) where change.isMissed {
                guard said[rides[i - 1].first] != nil, said[rides[i].first] != nil else { continue }
                (shown[i].isMissed, shown[i].lacksS) = (true, change.lacksS)
            }
            return OutsideJourney(
                id: id,
                rides: shown,
                before: hasWalk ? max(0, shown[0].dep - minute(start)) : 0,
                after: max(0, minute(end) - shown[shown.count - 1].arr),
                destination: destination,
                day: OutsideClock.day(Date(timeIntervalSince1970: start)),
                asOf: asOf,
                exact: start
            )
        }

        /// Where it is not known when the last ride is there: by the timetable, with the walks after it (`Journey.timetabledArrival`).
        private func timetabledEnd(_ last: Ride) -> Double {
            var at = Double(last.to?.aimedArr ?? arr), was: Double?
            for w in after {
                at += Double(w.metres >= 10 ? max(30, w.seconds) : w.seconds) +
                    (was.map { max(0, Double(w.dep) - $0) } ?? 0)
                was = Double(w.arr)
            }
            return (at / 60).rounded() * 60
        }

        private func ride(_ r: Ride, start: Double, end: Double) -> OutsideJourney.Ride {
            func minute(_ t: UInt32?) -> Double? {
                t.map { Double($0 / 60 * 60) }
            }
            let upper = r.own.uppercased(), category = LineColors.shownCategory(as: LineMode(engine: r.mode), upper)
            let number = category == upper && r.name.uppercased()
                .hasPrefix(upper) ? String(r.name.dropFirst(upper.count))
                .trimmingCharacters(in: .whitespaces) : r.name
            let line = ShownLine(category: category, number: number, operator: r.op, to: r.headsign),
                said = said[r.first],
                platform = r.from?.platform ?? ""
            return OutsideJourney.Ride(
                label: line.label,
                category: category,
                number: number,
                operator: r.op,
                toward: r.headsign,
                from: r.from?.name ?? "",
                to: r.to?.name ?? "",
                dep: minute(r.from?.dep) ?? start,
                arr: minute(r.to?.arr) ?? end,
                late: r.from.map { $0.late($0.dep, $0.aimedDep) } ?? 0,
                lateArr: r.to.map { $0.late($0.arr, $0.aimedArr) } ?? 0,
                platform: platform.isEmpty ? nil : platform,
                planned: platform.isEmpty ? nil : said?.planned.map { OutsidePlan.number(of: $0) ?? $0 },
                kind: line.mode == .boat ? .pier : line.mode == .train || line.mode == .cable ? .platform : .bay,
                trouble: said?.trouble,
                skipsBoth: said?.skipsFrom == true && said?.skipsTo == true ? true : nil,
                ask: ask(r)
            )
        }

        /// How the ride is asked for on its own (`Kante_V1_RideLeg.key`), where it is one trip by the timetable.
        private func ask(_ r: Ride) -> String? {
            guard r.legs == 1, let from = r.from, let to = r.to, from.isNameable, to.isNameable,
                  let dep = from.aimedDep, dep > 0 else { return nil }
            let line = (r.name.isEmpty ? r.own : r.name).filter { !$0.isWhitespace && $0 != "|" }
            return "\(from.station)|\(dep)|\(to.station)|\(line)"
        }
    }
}
