import Foundation

/// Engine/GetTrip as the widget "Next trip" asks it: how the rides of a journey run today, read as `OutsideBoard` reads the departures.
nonisolated enum OutsideTrip {
    /// All rides of a journey that can be asked for, one after the other: there are two or three. One the engine does not know is nil; without an answer the
    /// whole of it has failed.
    static func load(
        _ j: OutsideJourney,
        engine: String,
        send: (URLRequest) async throws -> (Data, URLResponse)
    ) async throws -> [OutsideJourney.Ride?] {
        var out: [OutsideJourney.Ride?] = []
        for r in j.rides {
            guard let ask = r.ask else { out.append(nil); continue }
            guard let request = request(ask, engine: engine) else { throw OutsideBoardError.noAnswer("no address") }
            let (data, response) = try await send(request)
            do { out.append(try ride(try OutsideBoard.message(data, response), ask)) } catch OutsideBoardError
                .unknownStop { out.append(nil) }
        }
        return out
    }

    /// The same over one line for all of them.
    static func ask(_ store: OutsideStore, now: Double) async -> [String: OutsideHeard] {
        let line = OutsideLine()
        defer { line.close() }
        return await ask(store, now: now, send: line.send)
    }

    /// Asks for the journeys that need it now, and keeps what came. An ask that failed leaves what was known.
    /// - Returns: what is known of all of them
    static func ask(
        _ store: OutsideStore,
        now: Double,
        send: (URLRequest) async throws -> (Data, URLResponse)
    ) async -> [String: OutsideHeard] {
        let heard = store.heard, engine = store.state.engine
        for j in OutsideJourney.due(of: store.journeys.map({ $0.with(heard[$0.id]) }), heard: heard, now: now) {
            var h = heard[j.id] ?? OutsideHeard(tried: now)
            h.tried = now
            do {
                let new = try await load(j, engine: engine, send: send)
                if let all = j.filled(new) {
                    let isWhole = j.isWhole(new, now: now)
                    (h.rides, h.at, h.isPart, h.since) = (all, now, isWhole ? nil : true, isWhole ? nil : j.asOf)
                }
                h.fails = 0
            } catch {
                h.fails += 1
            }
            store.keep(h, of: j.id)
        }
        return store.heard
    }

    static func request(_ ask: String, engine: String) -> URLRequest? {
        var message = PbWriter()
        message.string(1, ask)
        return OutsideBoard.request("GetTrip", message, engine: engine)
    }

    /// Trip: line 3, headsign 4, number 5, calls 6, cancelled 12, live_info 14 (state 1), where one gets on 17 and off 18. nil where it does not make the two stops.
    static func ride(_ bytes: ArraySlice<UInt8>, _ ask: String) throws -> OutsideJourney.Ride? {
        var r = PbReader(bytes), name = "", own = "", mode: UInt64 = 0, op = "", headsign = "", cancelled = false,
            isLive = false,
            calls: [Call] = [], from: UInt64?, to: UInt64?
        while let f = try r.next() {
            switch f.number {
            case 3:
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
            case 4: headsign = try f.string()
            case 6:
                calls.append(try Call(f.message()))
            case 12: cancelled = f.varint != 0
            case 14:
                // (observed or predicted, as `Kante_V1_Trip.isLive`)
                var l = try f.message()
                while let g = try l.next() { if g.number == 1 { isLive = g.varint == 1 || g.varint == 2 } }
            case 17: from = f.varint
            case 18: to = f.varint
            default: break
            }
        }
        guard let a = calls.first(where: { $0.seq == from }), let b = calls.first(where: { $0.seq == to }),
              let dep = a.dep ?? a.aimedDep, let arr = b.arr ?? b.aimedArr else { return nil }
        let upper = own.uppercased(), category = LineColors.shownCategory(as: LineMode(engine: mode), upper)
        let number = category == upper && name.uppercased().hasPrefix(upper) ? String(name.dropFirst(upper.count))
            .trimmingCharacters(in: .whitespaces) : name
        let line = ShownLine(category: category, number: number, operator: op, to: headsign), now = a.platform,
            plan = a.plannedLabel
        return OutsideJourney.Ride(
            label: line.label,
            category: category,
            number: number,
            operator: op,
            toward: headsign,
            from: a.station,
            to: b.station,
            dep: Double(dep),
            arr: Double(arr),
            late: a.late(a.dep, a.aimedDep),
            lateArr: b.late(b.arr, b.aimedArr),
            platform: now.isEmpty ? nil : now,
            planned: now.isEmpty || plan.isEmpty || plan == now ? nil : plan,
            kind: line.mode == .boat ? .pier : line.mode == .train || line.mode == .cable ? .platform : .bay,
            trouble: cancelled ? .cancelled : a.skipped ? .from : b.skipped ? .to : nil,
            skipsBoth: a.skipped && b.skipped ? true : nil,
            isLive: isLive ? true : nil,
            ask: ask
        )
    }

    /// StopCall: seq 1, quay 2 (station_name 4, label 5), arr 3, dep 4, aimed_arr 5, aimed_dep 6, planned_label 7, skipped 8, live 10.
    private struct Call {
        var seq: UInt64 = 0, station = "", label = "", arr: UInt64?, dep: UInt64?, aimedArr: UInt64?, aimedDep: UInt64?,
            planned = "", skipped = false, live = false

        init(_ message: PbReader) throws {
            var r = message
            while let f = try r.next() {
                switch f.number {
                case 1: seq = f.varint
                case 2:
                    var q = try f.message()
                    while let g = try q.next() {
                        if g.number == 4 { station = try g.string() } else if g.number == 5 { label = try g.string() }
                    }
                case 3: arr = f.varint
                case 4: dep = f.varint
                case 5: aimedArr = f.varint
                case 6: aimedDep = f.varint
                case 7: planned = try f.string()
                case 8: skipped = f.varint != 0
                case 10: live = f.varint != 0
                default: break
                }
            }
        }
        var platform: String { Self.number(label) }
        var plannedLabel: String { Self.number(planned) }
        /// "7" of "7AB"; any other label as it is.
        private static func number(_ s: String) -> String {
            guard let m = s.wholeMatch(of: #/(\d+)[ A-Za-z-]+/#), s.contains(where: \.isLetter) else { return s }
            return String(m.1)
        }
        func late(_ expected: UInt64?, _ aimed: UInt64?) -> Int {
            guard live, let expected, let aimed else { return 0 }
            return max(0, Int(expected) / 60 - Int(aimed) / 60)
        }
    }
}
