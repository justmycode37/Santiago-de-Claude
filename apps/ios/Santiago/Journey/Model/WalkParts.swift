import CoreLocation
import Foundation

// The engine's walk as the sheet and the map show it (apps/web/src/engine-walk.ts): its line, its floors and its directions.

nonisolated struct WalkDirection: Hashable, Sendable {
    enum Kind: Sendable { case depart, walk, stairsUp, stairsDown, arrive }
    var kind: Kind
    /// "stairs", "escalator", "ramp" or "lift".
    var connector: String?
    var text: String
    var coordinates: [CLLocationCoordinate2D] = []
    /// The floors it goes between.
    var from: Double?
    var to: Double?

    static func == (a: Self,
                    b: Self) -> Bool
    {
        a.kind == b.kind && a.connector == b.connector && a.text == b.text && a.from == b.from && a
            .to == b.to
    }
    func hash(into h: inout Hasher) {
        h.combine(text); h.combine(kind)
    }
}

/// What is on a walk.
nonisolated struct WalkFacts: Hashable, Sendable {
    var stairsUp = 0, stairsDown = 0, escalators = 0, lifts = 0
    var stepFree = false, approximate = false

    init(_ w: Kante_V1_Walk) {
        (stairsUp, stairsDown, escalators, lifts) = (
            Int(w.stairsUp),
            Int(w.stairsDown),
            Int(w.escalators),
            Int(w.lifts)
        )
        (stepFree, approximate) = (w.stepFree, w.approximate)
    }
}

nonisolated struct WalkParts: Sendable {
    struct FloorChange: Sendable {
        var at: CLLocationCoordinate2D; var from: Double; var to: Double; var connector: String?
    }

    var coordinates: [CLLocationCoordinate2D]
    var levels: [Double?]
    /// Metres; nil where the way drawn is much longer than the time counted (the official change time).
    var metres: Int?
    var directions: [WalkDirection]
    var facts: WalkFacts
    var climb: Int
    /// Up to here, and from here on, no way is mapped: a guess.
    var approxTo: Int?
    var approxFrom: Int?
    /// All of it is a guess, or a straight line (`noPath`).
    var approximate: Bool
    var noPath = false
    var covered: [(kind: Kante_V1_CoverKind, from: Int, to: Int)]
    var floors: [FloorChange]
    var walkS: Double

    var isUnchecked: Bool { approximate || noPath || approxTo != nil || approxFrom != nil || facts.approximate }

    private static func metres(_ c: some Sequence<CLLocationCoordinate2D>) -> Double {
        var last: CLLocationCoordinate2D?, m = 0.0
        for p in c { if let last { m += OutsideModel.distanceM(last, p) }; last = p }
        return m
    }

    private static func connector(_ k: Kante_V1_WalkStepKind) -> (name: String, up: Bool?)? {
        switch k {
        case .stairsUp: return ("stairs", true)
        case .stairsDown: return ("stairs", false)
        case .escalatorUp: return ("escalator", true)
        case .escalatorDown: return ("escalator", false)
        case .rampUp: return ("ramp", true)
        case .rampDown: return ("ramp", false)
        case .lift: return ("lift", nil)
        default: return nil
        }
    }

    /// The walk along its line; nil where the engine has no line.
    init?(_ w: Kante_V1_Walk) {
        let coords = Polyline.decode(w.geometry), last = coords.count - 1
        guard last >= 1 else { return nil }
        // (places past the line's end are the engine's mistake, not a reason to stop)
        func cut(_ a: Int, _ b: Int) -> [CLLocationCoordinate2D] {
            let a = max(0, a),
                b = min(b, last); return a <= b ?
                Array(coords[a ... b]) : []
        }
        let given = w.levels.map { $0.hasLevel ? Double($0.level) : nil }
        var levels: [Double?] = given.isEmpty ? coords.map { _ in nil } : given
        func level(_ i: Int) -> Double? {
            levels.indices.contains(i) ? levels[i] : nil
        }
        let path = !w.approximate
        let to = path && w.hasApproxStart && w.approxStart > 0 ? min(Int(w.approxStart), last) : nil
        let from = path && w.hasApproxEnd && Int(w.approxEnd) < last ? Int(w.approxEnd) : nil
        let r0 = to ?? 0, r1 = from ?? last
        let floors = given.indices.filter { $0 >= r0 && $0 <= r1 }.compactMap { given[$0] }
        let climbs = floors.contains { $0 != floors[0] } || w.steps
            .contains {
                Int($0.from) >= r0 && Int($0.to) <= r1 && $0.hasToLevel && $0.toLevel != ($0.hasLevel ? $0.level : 0)
            }
        let all = (to != nil || from != nil) && (r1 <= r0 || (!climbs && Self.metres(cut(r0, r1)) < 0.5))
        var dirs: [WalkDirection] = []
        for s in w.steps where s.kind != .arrive {
            let a = Int(s.from), b = Int(s.to), v = Self.connector(s.kind)
            let fromLevel = s.hasLevel ? Double(s.level) : level(a),
                toLevel = s.hasToLevel ? Double(s.toLevel) : level(b)
            let change = v != nil && toLevel != nil && toLevel! != (fromLevel ?? 0)
            let down = v?.up == false || (change && toLevel! < (fromLevel ?? 0)),
                up = v?.up == true || (change && !down)
            let d = WalkDirection(
                kind: down ? .stairsDown : up ? .stairsUp : dirs.isEmpty ? .depart : .walk,
                connector: v?.name,
                text: s.text,
                coordinates: cut(max(a, r0), min(b, r1)),
                from: change ? fromLevel ?? 0 : nil,
                to: change ? toLevel : nil
            )
            if change {
                let flight = cut(a, b), total = Self.metres(flight)
                var walked = 0.0
                for k in flight.indices {
                    if k > 0 { walked += OutsideModel.distanceM(flight[k - 1], flight[k]) }
                    if levels.indices
                        .contains(a + k)
                    {
                        levels[a + k] = k == flight.count - 1 ? d.to! : d
                            .from! + (total > 0 ? walked / total : 0) * (d.to! - d.from!)
                    }
                }
            }
            if !(b > a && d.coordinates.count < 2 && !change && (to != nil || from != nil)) { dirs.append(d) }
        }
        let pathS = w.steps.reduce(0) { $0 + Int($1.durS) }
        func about(_ c: [CLLocationCoordinate2D]) -> Int {
            max(10, Int((Self.metres(c) / 10).rounded()) * 10)
        }
        if all { dirs = [WalkDirection(
            kind: .depart,
            text: String(localized: "Walk about \(about(coords)) m where no way is mapped"),
            coordinates: coords
        )] } else {
            if let to {
                if dirs.first?.kind == .depart { dirs[0].kind = .walk }
                dirs.insert(
                    WalkDirection(kind: .depart,
                                  text: String(localized: "Walk about \(about(cut(0, to))) m where no way is mapped"),
                                  coordinates: cut(
                                      0,
                                      to
                                  )),
                    at: 0
                )
            }
            if let from { dirs.append(WalkDirection(
                kind: .walk,
                text: String(localized: "Then about \(about(cut(from, last))) m where no way is mapped"),
                coordinates: cut(from, last)
            )) }
        }
        if w.noStepFreeDoor { dirs.append(WalkDirection(
            kind: .walk,
            text: String(localized: "No step-free entrance is mapped for this building")
        )) }
        if w.hasDoor {
            dirs.append(WalkDirection(
                kind: .walk,
                text: !w.door.addr.isEmpty ? String(localized: "In at the entrance, \(w.door.addr)")
                    : w.door
                    .kind == .main ? String(localized: "In at the main entrance") :
                    String(localized: "In at the door marked on the map"),
                coordinates: [w.door.pos.coordinate]
            ))
        }
        if w.hasFlatter, !dirs.isEmpty {
            let min = Int((Double(w.flatter.extraS) / 60).rounded()), less = Int(w.flatter.lessClimbM)
            dirs.insert(
                WalkDirection(
                    kind: .walk,
                    text: min >= 1 ?
                        String(localized: "There is time for a flatter way: \(less) m less uphill, \(min) min longer")
                        : String(localized: "There is time for a flatter way: \(less) m less uphill")
                ),
                at: 0
            )
        }
        self.coordinates = coords
        self.levels = levels
        self
            .metres = (w.kind == .transfer || w.hasOfficialMinS) && pathS > Int(w.durationS) + 150 ? nil :
            Int(w.distanceM)
        self.directions = dirs
        self.facts = WalkFacts(w)
        self.climb = Int(w.climbM)
        self.approxTo = to
        self.approxFrom = from
        self.approximate = all
        self.covered = w.covered.filter { $0.from < $0.to && Int($0.from) < last }.map { (
            $0.kind,
            Int($0.from),
            min(Int($0.to), last)
        ) }
        self.floors = dirs.compactMap { d in
            guard let a = d.from, let b = d.to, let at = d.coordinates.first else { return nil }
            return FloorChange(at: at, from: a, to: b, connector: d.connector)
        }
        self.walkS = Double(w.durationS)
        if w.approximate {
            approximate = true
            noPath = true
            metres = Int(w.distanceM)
            self.floors = []
        }
    }

    // MARK: In words

    static func features(up: Int, down: Int, escalators: Int, lifts: Int) -> [String] {
        var text: [String] = []
        if up > 0 { text.append(up == 1 ? String(localized: "1 step up") : String(localized: "\(up) steps up")) }
        if down >
            0 { text.append(down == 1 ? String(localized: "1 step down") : String(localized: "\(down) steps down")) }
        if escalators >
            0
        {
            text
                .append(escalators == 1 ? String(localized: "escalator") :
                    String(localized: "\(escalators) escalators"))
        }
        if lifts > 0 { text.append(lifts == 1 ? String(localized: "lift") : String(localized: "\(lifts) lifts")) }
        return text
    }

    /// What is on the walk's parts: "30 steps up", "2 escalators", "lift"; whether it can be said to be step-free.
    static func features(_ facts: [WalkFacts], unchecked: Bool,
                         stepFreeAsked: Bool) -> (text: [String], stepFree: Bool)
    {
        func sum(_ k: KeyPath<WalkFacts, Int>) -> Int {
            facts.reduce(0) { $0 + $1[keyPath: k] }
        }
        let esc = sum(\.escalators), lifts = sum(\.lifts), text = features(
            up: sum(\.stairsUp),
            down: sum(\.stairsDown),
            escalators: esc,
            lifts: lifts
        )
        return (
            text,
            !facts.isEmpty && facts.allSatisfy(\.stepFree) && !unchecked && (esc + lifts > 0 || stepFreeAsked)
        )
    }
}
