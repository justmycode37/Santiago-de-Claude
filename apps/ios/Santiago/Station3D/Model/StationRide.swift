import Foundation

/// A train, tram or bus of the walk as the station view keeps it: what is known of its coaches, where it stands, which coach is
/// yours, and what is said about it (station-view.ts `TrainState`, `trainCard`).
nonisolated struct StationRide: Identifiable, Sendable {
    var train: StationTrain
    var shown: TrainShown?
    var layout: TrainLayout?
    /// The coaches to use, by their index in the layout.
    var target: Set<Int> = []
    var plan: CoachPlan?
    var planned: Bool
    /// Why there is no coach of your class, where the way leads to the nearest door.
    var nearestWhy: CoachPlan.Missing?
    /// The other vehicle stands at the same track: this one is not drawn now.
    var hidden = false

    var id: StationTrain.Role { train.role }
    var isBoarding: Bool { train.role == .board }

    init(_ t: StationTrain) {
        train = t; planned = !t.isTrain
    }

    /// The rides of a walk: the one you come from first. Where both use the same track or stop, only the one you take is drawn.
    static func rides(of r: Station3DRequest) -> [StationRide] {
        var out = [r.alight?.with(role: .alight), r.board?.with(role: .board)].compactMap { $0 }.map(StationRide.init)
        if let a = r.alight, let b = r.board, a.mode == b.mode {
            let pk = StationRouter.platformKey, sameRef = pk(a.alight.ref) == pk(b.board.ref)
            let same = a.isTrain ? a.alight.key != nil && a.alight.key == b.board.key && !a.alight.ref
                .isEmpty && sameRef : a.alight.uic == b.board.uic && sameRef
            if same { out[0].hidden = true }
        }
        return out
    }

    /// Your end of the plan.
    var mine: CoachPlan.End? { plan.flatMap { isBoarding ? $0.board : $0.alight } }

    /// Whether the way may lead to the nearest door: it is known what the train is, and no coach of your class was found.
    var wantsNearestDoor: Bool {
        train.isTrain && isBoarding && shown != nil && planned && !(plan?.board?.door != nil && plan?.nearest == nil)
    }

    /// Lays the vehicle at its platform or stop.
    mutating func place(in model: Station3D.Model) {
        let end = train.end
        target = mine.map { [$0.idx] } ?? []
        if train.isTrain {
            let lay = plan?.nearest != nil ? plan?.lay : nil
            layout = TrainLayout.layout(model, ref: train.ref, coaches: lay != nil ? nil : shown?.coaches,
                                        sectors: lay?.sectors ?? shown?.sectors ?? TrainFormation
                                            .sectorList(train.sectors), approx: true, around: lay?.around,
                                        maxLen: lay?.maxLen)
        } else {
            layout = TrainLayout.atStop(
                model,
                kind: train.mode == .tram ? .tram : .bus,
                uic: end.uic,
                ref: end.ref,
                at: end.coordinate.map(model.toLocal),
                heading: end.heading
            )
        }
    }

    /// It as the scene draws it.
    var vehicle: StationVehicle? {
        guard !hidden, let layout else { return nil }
        let door = mine?.door
        return StationVehicle(
            role: train.role,
            layout: layout,
            targets: target,
            sector: door?.sector,
            door: door,
            nearest: plan?.nearest != nil,
            title: title,
            heading: train.end.heading,
            sectors: plan?.nearest != nil ? plan?.lay?.sectors ?? [] : shown?.sectors ?? TrainFormation
                .sectorList(train.sectors)
        )
    }

    /// The door as an end of the way.
    var doorStop: StationRouter.StopRef? { mine?.door.map { StationRouter.StopRef(
        uic: train.uic,
        ref: train.ref,
        sector: $0.sector,
        at: $0.xy
    ) } }

    /// "Tram 9".
    var title: String {
        let name = train.line.isEmpty ? train.category : train.line
        switch train.mode {
        case .tram: return String(localized: "Tram \(name)").trimmingCharacters(in: .whitespaces)
        case .bus: return String(localized: "Bus \(name)").trimmingCharacters(in: .whitespaces)
        default: return name
        }
    }

    // MARK: - The coaches in a row

    struct Car: Identifiable, Hashable, Sendable {
        var id: Int
        var coach: TrainCoach?
        var sector: String
        /// The first of its sector: the letter is written under it.
        var startsSector = false
        var mine: Bool

        /// What is written under it: "Business", "Closed", "Open to all".
        var words: [String] {
            guard let c = coach else { return [] }
            return [c.business ? String(localized: "Business") : nil,
                    c.closed ? String(localized: "Closed") : c.declassed ? String(localized: "Open to all") : nil]
                .compactMap { $0 }
        }
    }
    /// The coaches from sector A on; empty where nothing is known of them.
    var cars: [Car] {
        let laid = layout.map { $0.approx ? [] : $0.cars } ?? []
        var out: [Car]
        if laid.isEmpty {
            out = (train.isTrain ? shown?.coaches ?? [] : []).enumerated().map { Car(
                id: $0,
                coach: $1,
                sector: $1.sectors.first ?? "",
                mine: target.contains($0)
            ) }
        } else {
            out = laid.map { c in
                let mid = (c.s0 + c.s1) / 2, own = c.coach?.sectors.first
                return Car(
                    id: c.idx,
                    coach: c.coach,
                    sector: own ?? layout!.sectors.first { mid >= min($0.s0, $0.s1) && mid <= max($0.s0, $0.s1) }?
                        .name ?? "",
                    mine: target.contains(c.idx)
                )
            }
        }
        let names = layout?.sectors.map(\.name) ?? []
        if names.count > 1, names[0] > names[names.count - 1] { out.reverse() }
        Self.markSectors(&out)
        return out
    }
    /// The coaches are known, but not where they stand here.
    var isUnplaced: Bool { (layout?.approx != false || layout!.cars.isEmpty) && shown?.coaches != nil }

    static func coachName(_ c: TrainCoach) -> String {
        switch c.kind {
        case .loco: String(localized: "Locomotive")
        case .restaurant: String(localized: "Restaurant")
        case .sleeper: String(localized: "Sleeping car")
        case .luggage, .other: String(localized: "No seats")
        case .coach:
            switch c.classes {
            case .both: String(localized: "1st and 2nd class")
            case .first: String(localized: "1st class")
            default: String(localized: "2nd class")
            }
        }
    }
    /// Coaches of which only the order is known, from sector A on.
    static func row(_ coaches: [TrainCoach]) -> [Car] {
        var out = coaches.enumerated().map { Car(id: $0, coach: $1, sector: $1.sectors.first ?? "", mine: false) }
        let known = out.map(\.sector).filter { !$0.isEmpty }
        if let a = known.first, let z = known.last, a > z { out.reverse() }
        markSectors(&out)
        return out
    }
    private static func markSectors(_ cars: inout [Car]) {
        var last = ""
        for i in cars
            .indices { cars[i].startsSector = !cars[i].sector.isEmpty && cars[i].sector != last; last = cars[i].sector }
    }
    /// A coach in words.
    func spoken(_ car: Car) -> String {
        Self.spoken(car, isBoarding: isBoarding)
    }
    static func spoken(_ car: Car, isBoarding: Bool) -> String {
        var out: [String] = []
        if let c = car.coach {
            out.append(Self.coachName(c))
            if let n = c.number { out.append(String(localized: "coach \(String(n))")) }
            if c.business { out.append(String(localized: "Business")) }
            if c.closed { out.append(String(localized: "closed")) }
            else if c.declassed { out.append(String(localized: "open to all classes today")) }
            if c.wheelchair { out.append(String(localized: "wheelchair spaces")) }
            if c.bike { out.append(String(localized: "bikes")) }
            if c.family { out.append(String(localized: "family zone")) }
            if let to = c.goesTo { out.append(String(localized: "goes to \(to)")) }
            if !c.sectors.isEmpty {
                let list = c.sectors.formatted(.list(type: .and))
                out
                    .append(c.sectors
                        .count > 1 ? String(localized: "sectors \(list)") : String(localized: "sector \(list)"))
            }
            if car
                .mine
            {
                out
                    .append(isBoarding ? String(localized: "get on here") :
                        String(localized: "you arrive in this coach"))
            }
        } else {
            out.append(String(localized: "Coach"))
            if !car.sector.isEmpty { out.append(String(localized: "sector \(car.sector)")) }
        }
        return out.joined(separator: ", ")
    }
}

/// What the card of a train, tram or bus says.
nonisolated struct StationRideSay: Hashable, Sendable {
    /// "IC 8 · 819", "Arriving: Tram 9".
    var name: String
    /// "to Brig · platform 7 · 14:07".
    var place: String
    /// It shares its track with the other one: what is drawn.
    var berth: String?
    var showIt: String?
    /// What to do, in bold: "Get on coach 5 · sector B".
    var lead: String?
    var text = ""
    var source: String?

    private static func minutes(_ s: Int) -> String {
        s < 45 ? String(localized: "under a minute") : SwissTime
            .minutes(Int((Double(s) / 60).rounded()))
    }

    /// `shared`: the other vehicle uses the same track. `details`: Developer options are on.
    init(_ r: StationRide, travelClass k: Int, wheelchair: Bool, shared: Bool, details: Bool) {
        let t = r.train, board = r.isBoarding, line = t.line.isEmpty ? t.category : t.line
        let own = t.isTrain ? (t.number.isEmpty ? line : "\(line) · \(t.number)") : r.title
        name = board ? own : String(localized: "Arriving: \(own)")
        var bits: [String] = []
        if !t.headsign.isEmpty { bits.append(String(localized: "to \(t.headsign)")) }
        bits
            .append(t.isTrain ? String(localized: "platform \(t.ref)") : t.ref.isEmpty ? t.end
                .name : String(localized: "stop \(t.ref)"))
        if board, let d = t.departure { bits.append(SwissTime.clock(UInt32(max(0, d + (t.delayS ?? 0))))) }
        place = bits.joined(separator: " · ")
        if shared {
            if r.hidden {
                switch (t.isTrain, board) {
                case (true, true): berth = String(localized: "Same track as the train you arrive in: not drawn now.")
                case (true, false): berth = String(localized: "Same track as the one you take: not drawn now.")
                case (false, true): berth = String(localized: "Same stop as the train you arrive in: not drawn now.")
                case (false, false): berth = String(localized: "Same stop as the one you take: not drawn now.")
                }
                showIt = board ? String(localized: "Show the vehicle you take here") :
                    String(localized: "Show the vehicle you arrive in here")
            } else {
                switch (t.isTrain, board) {
                case (true, true): berth = String(localized: "Shown here; the train you arrive in uses the same track.")
                case (true, false): berth = String(localized: "Shown here; the one you take uses the same track.")
                case (false, true): berth = String(localized: "Shown here; the train you arrive in uses the same stop.")
                case (false, false): berth = String(localized: "Shown here; the one you take uses the same stop.")
                }
            }
        }
        guard t.isTrain else {
            let drawn = r.layout?.cars.isEmpty == false
            switch (details, drawn, t.mode) {
            case (false, true, _): text = String(localized: "Approximate stopping position.")
            case (false, false, _): text = String(localized: "Stopping position unavailable.")
            case (true, true,
                  .tram): text =
                String(
                    localized: "A typical tram is drawn at its stop: its shape and the exact place it stops are approximate."
                )
            case (true, true,
                  _): text =
                String(
                    localized: "A typical bus is drawn at its stop: its shape and the exact place it stops are approximate."
                )
            case (true, false,
                  .tram): text =
                String(
                    localized: "Where the tram stops is not known here (no direction of travel, or the stop is not in this station’s model)."
                )
            case (true, false,
                  _): text =
                String(
                    localized: "Where the bus stops is not known here (no direction of travel, or the stop is not in this station’s model)."
                )
            }
            return
        }
        let s = r.shown, p = r.plan, mine = r.mine
        var lines: [String] = []
        if s == nil || !r.planned { lines = [String(localized: "Looking up the order of the coaches…")] }
        else if let nearest = p?.nearest, let mine, board {
            lead = mine.door?.sector
                .map { String(localized: "Get on at the nearest door · sector \($0)") } ??
                String(localized: "Get on at the nearest door")
            if let sec = mine
                .seconds
            {
                lines
                    .append(sec < 45 ? String(localized: "Under a minute on foot.") :
                        String(localized: "\(Self.minutes(sec)) on foot."))
            }
            if let why = Self.why(r.nearestWhy, r, k, nearest: true) { lines.append(why) } else {
                lines
                    .append(k == 1 ?
                        String(
                            localized: "Where its 1st class coaches are isn’t published for this train, so the way leads to its nearest door. First class coaches have a yellow band and a 1 by the doors."
                        )
                        :
                        String(
                            localized: "Where its 2nd class coaches are isn’t published for this train, so the way leads to its nearest door. Second class coaches have a 2 by the doors."
                        ))
            }
            if nearest ==
                .arrival
            {
                lines
                    .append(String(localized: "Where on the platform it stops isn’t known either: check the display."))
            }
        } else if let mine, let coach = s?.coaches.flatMap({ $0.indices.contains(mine.idx) ? $0[mine.idx] : nil }) {
            let sector = mine.door?.sector ?? (coach.sectors.isEmpty ? nil : coach.sectors.joined(separator: "–")),
                n = coach.number.map(String.init)
            if board {
                lead = switch (n, sector) {
                case (let n?, let x?): String(localized: "Get on coach \(n) · sector \(x)")
                case (let n?, nil): String(localized: "Get on coach \(n)")
                case (nil, let x?): String(localized: "Get on this coach · sector \(x)")
                case (nil, nil): String(localized: "Get on this coach")
                }
                let chairs = p!.board != nil && coach.wheelchair && wheelchair
                lines
                    .append(k == 1 ?
                        (chairs ? String(localized: "1st class, with wheelchair spaces.") :
                            String(localized: "1st class."))
                        :
                        (chairs ? String(localized: "2nd class, with wheelchair spaces.") :
                            String(localized: "2nd class.")))
                switch (p!.board?.seconds, p!.alight?.seconds) {
                case (let a?, let b?): lines
                    .append(
                        String(
                            localized: "The shortest walk: \(Self.minutes(a)) to its door here and \(Self.minutes(b)) from it at \(t.alight.name)."
                        )
                    )
                case (let a?, nil): lines
                    .append(String(localized: "The shortest walk: \(Self.minutes(a)) to its door here."))
                case (nil, let b?): lines
                    .append(String(localized: "The shortest walk: \(Self.minutes(b)) from it at \(t.alight.name)."))
                case (nil, nil): break
                }
                if let to = coach
                    .goesTo
                { lines.append(String(localized: "The train splits on the way: this coach goes to \(to)."))
                }
            } else {
                lead = switch (n, sector) {
                case (let n?, let x?): String(localized: "You arrive in coach \(n) · sector \(x)")
                case (let n?, nil): String(localized: "You arrive in coach \(n)")
                case (nil, let x?): String(localized: "You arrive in this coach · sector \(x)")
                case (nil, nil): String(localized: "You arrive in this coach")
                }
                lines
                    .append(p!.alight?.seconds
                        .map {
                            String(
                                localized: "The coach suggested where you got on: \(Self.minutes($0)) from its door to where you go next."
                            )
                        }
                        ?? String(localized: "The coach suggested where you got on."))
            }
        } else if let m = p?.missing, board {
            lead = String(localized: "No coach to suggest")
            lines = [
                Self
                    .why(m, r, k, nearest: false) ??
                    String(localized: "There is no way here to the doors of its coaches."),
                String(localized: "The way leads to the platform.")
            ]
        } else if r.isUnplaced {
            lines =
                [details ?
                    String(
                        localized: "This station’s model does not have the sectors of this platform, so the coaches cannot be shown where they stop."
                    )
                    : String(localized: "Coach positions unavailable for this platform.")]
        } else if let sectors = s?.sectors, let a = sectors.first, let z = sectors.last {
            lead = switch (board, sectors.count > 1) {
            case (true, true): String(localized: "Stops in sectors \(a)–\(z)")
            case (true, false): String(localized: "Stops in sector \(a)")
            case (false, true): String(localized: "Arrives in sectors \(a)–\(z)")
            case (false, false): String(localized: "Arrives in sector \(a)")
            }
            lines =
                [Self
                    .noOrder(s!.missing) ??
                    (!board && s!
                        .coaches != nil ?
                        String(
                            localized: "Which coach you are in is known only for a ride on one train from where you got on."
                        )
                        : String(localized: "No order of its coaches is published for this train."))]
        } else if r.cars.isEmpty { lines = [String(localized: "Where on the platform it stops is not known.")] }
        let named = mine.flatMap { m in s?.coaches.map { $0.indices.contains(m.idx) } } ?? false
        if board, let section = t.section, !named || p?.nearest != nil {
            // (what to do comes first: which part of the train)
            if let l = lead { lines.insert("\(l).", at: 0) }
            lead = String(localized: "Board the section for \(section)")
        }
        text = lines.joined(separator: " ")
        var src =
            [s?
                .coaches != nil ? String(localized: "Coaches: Train Formation Service, opentransportdata.swiss") :
                String(localized: "Sectors: timetable")]
        if let c = s?
            .crowd
        {
            src
                .append(c
                    .fromBoard ?
                    String(localized: "occupancy forecast: opentransportdata.swiss via transport.opendata.ch") :
                    String(localized: "occupancy forecast: opentransportdata.swiss"))
        }
        source = src.joined(separator: " · ")
    }

    private static func why(_ m: CoachPlan.Missing?, _ r: StationRide, _ k: Int, nearest: Bool) -> String? {
        let to = r.train.alight.name, first = k == 1
        switch m {
        case .travelClass:
            return nearest ?
                (first ?
                    String(
                        localized: "No open 1st class coach is listed for this train: the way leads to its nearest open coach."
                    )
                    :
                    String(
                        localized: "No open 2nd class coach is listed for this train: the way leads to its nearest open coach."
                    ))
                :
                (first ? String(localized: "No open 1st class coach is listed for this train.") :
                    String(localized: "No open 2nd class coach is listed for this train."))
        case .wheelchair:
            return nearest ?
                (first ?
                    String(
                        localized: "No 1st class coach with wheelchair spaces is listed for this train: the way leads to its nearest open coach; ask the staff on the platform."
                    )
                    :
                    String(
                        localized: "No 2nd class coach with wheelchair spaces is listed for this train: the way leads to its nearest open coach; ask the staff on the platform."
                    ))
                :
                (first ?
                    String(
                        localized: "No 1st class coach with wheelchair spaces is listed for this train: ask the staff on the platform."
                    )
                    :
                    String(
                        localized: "No 2nd class coach with wheelchair spaces is listed for this train: ask the staff on the platform."
                    ))
        case .unreachable:
            return nearest ?
                (first ?
                    String(
                        localized: "None of its 1st class coaches can be walked to from here: the way leads to its nearest open coach."
                    )
                    :
                    String(
                        localized: "None of its 2nd class coaches can be walked to from here: the way leads to its nearest open coach."
                    ))
                :
                (first ? String(localized: "None of its 1st class coaches can be walked to from here.") :
                    String(localized: "None of its 2nd class coaches can be walked to from here."))
        case .unmatched:
            return first ? String(localized: "None of its 1st class coaches is listed both here and at \(to).") :
                String(localized: "None of its 2nd class coaches is listed both here and at \(to).")
        case .portion:
            if r.train.section != nil { return String(localized: "Check the coach displays.") }
            var parts: [String] = []
            for c in r.shown?.coaches ?? [] { if let g = c.goesTo, !parts.contains(g) { parts.append(g) } }
            return nearest || parts
                .isEmpty ?
                String(
                    localized: "The train splits on the way and its data does not say which part stops at \(to): check the signs on the platform."
                )
                :
                String(
                    localized: "The train splits on the way (to \(parts.formatted(.list(type: .and)))) and its data does not say which part stops at \(to): check the signs on the platform."
                )
        case nil: return nil
        }
    }
    private static func noOrder(_ m: TrainShown.Missing?) -> String? {
        switch m {
        case .nokey: String(localized: "The order of its coaches isn’t available right now.")
        case .failed: String(localized: "The order of its coaches could not be loaded.")
        case .unplaced: String(localized: "Its coaches are listed, but not where they stop at this platform.")
        case .pending: String(localized: "The order of its coaches is published about three hours before it starts.")
        default: nil
        }
    }
    static func crowd(_ level: Int) -> String {
        level == 1 ? String(localized: "few people") : level == 2 ? String(localized: "some people") :
            String(localized: "many people")
    }
}
