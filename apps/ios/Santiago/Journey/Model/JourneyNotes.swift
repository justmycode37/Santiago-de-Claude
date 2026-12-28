import Foundation

// What a journey says besides its times (apps/web/src/app/journey-notes.ts, apps/web/src/app/leeway.ts, docs/journeys.md "What a
// journey says"): the engine's alerts, cancelled rides, tight changes, what is on a walk (steps, escalators, lifts),
// boarding without steps, the official change time, frequency-based rides, a vehicle that goes on as another line.
// Each fact is said once, where it matters, and nothing is said when there is nothing to say. Plain English in, no
// UI: the tests check it with made-up engine answers.

/// A change between two rides: the seconds to spare after the walk, and how it looks.
nonisolated struct ChangeSpare: Sendable, Equatable {
    enum Level: Sendable {
        case ok, tight, missed
        /// - Parameter isAsPlanned: it still fits the engine's own walk (`JourneyRide.isAsPlanned`): only ours takes longer
        init(_ seconds: Double, isAsPlanned: Bool) {
            self = seconds < 0 && !isAsPlanned ? .missed : seconds < 120 ? .tight : .ok
        }
    }
    var seconds: Int
    var level: Level
    /// Less than the extra change time of Settings.
    var short: Bool
}

nonisolated extension JourneyRide {
    /// The change to `next` still fits the engine's own walk (`walkS`; nil: it has none for it): both platforms are the planned ones, and the time
    /// between the trains as they now run (`roomS`, less a stay) is not a minute shorter than that walk. None at all is too little for any walk. With too
    /// little time by our own walk it is then tight, not missed (`isAsPlanned` in apps/web/src/app/journey-notes.ts).
    func isAsPlanned(to next: JourneyRide, roomS: Double, walkS: Double?) -> Bool {
        guard let walkS, roomS > 0, walkS - roomS < 60 else { return false }
        return QuayText.changedFrom(to) == nil && QuayText.changedFrom(next.from) == nil
    }
}

nonisolated extension Journey {
    /// The engine's own time for the walk before its ride `n`, also where a station's own way has its place; nil: it has none for it.
    func engineWalkS(before n: Int) -> Double? {
        var ride = 0, walks: [Kante_V1_Walk] = []
        for part in plannedParts {
            switch part {
            case .walk(let w): walks.append(w)
            case .ride:
                if ride == n { return walks.isEmpty ? nil : walks.reduce(0) { $0 + Double($1.durationS) } }
                (ride, walks) = (ride + 1, [])
            }
        }
        return nil
    }
}

nonisolated enum JourneyNotes {
    // MARK: Changes

    /// Every change of the journey: the time between getting off and the next departure (live), less the walk.
    /// `extraMin`: the extra change time of Settings (a change with less to spare than that is short).
    static func changeSpares(_ j: Journey, extraMin: Int = 0) -> [ChangeSpare] {
        var out: [ChangeSpare] = []
        var prev: JourneyRide?
        var walkS = 0, rides = 0
        for part in j.parts {
            switch part {
            case .walk(let w):
                // the via's stay is between the rides: no change of the two
                if w.kind == .toVia || w.kind == .fromVia { prev = nil }
                if prev != nil { walkS += Int(w.durationS) }
            case .ride(let ride):
                if let prev, let a = prev.to.expectedArr, let d = ride.from.expectedDep {
                    let s = Int(d) - Int(a) - walkS
                    out.append(ChangeSpare(
                        seconds: s,
                        level: .init(Double(s), isAsPlanned: prev.isAsPlanned(
                            to: ride,
                            roomS: Double(d) - Double(a),
                            walkS: j.engineWalkS(before: rides)
                        )),
                        short: extraMin > 0 && s < extraMin * 60
                    ))
                }
                prev = ride
                (walkS, rides) = (0, rides + 1)
            }
        }
        return out
    }

    /// "2 min to spare", "tight", "too late".
    static func spareText(_ s: Int) -> String {
        s < 0 ? String(localized: "too late") : s < 60 ? String(localized: "tight") :
            String(localized: "\(s / 60) min to spare")
    }

    /// What a row of the list says about a journey besides its times: `flag` (its tightest change: tight or missed;
    /// nil when every change is easy) and `alert` (the most serious of the engine's alerts the row does not show
    /// otherwise: not the cancelled ride, the tight change or the long walk, not one about the walk from where you
    /// start or to the destination, not the first ride's changed platform, which the row's platform shows).
    struct RowNotes: Sendable {
        var cancelled: Bool
        var flag: ChangeSpare.Level?
        var alert: Kante_V1_JourneyAlert?
    }

    /// `shown`: the spares the open journey's steps say, where they are known.
    static func rowNotes(_ j: Journey, extraMin: Int = 0, shown: [ChangeSpare]? = nil) -> RowNotes {
        let spares = shown ?? changeSpares(j, extraMin: extraMin)
        let flag: ChangeSpare.Level? = spares.contains { $0.level == .missed } ? .missed : spares
            .contains { $0.level == .tight || $0.short } ? .tight : nil
        let said: Set<Kante_V1_AlertKind> = [.cancelled, .tightChange, .missedConnection, .longWalk]
        let first = j.api.legs.firstIndex { $0.rideLeg != nil }
        let alert = j.alerts.filter { a in
            let w = walkOf(j.api, a)
            return a.severity.rawValue > Kante_V1_AlertSeverity.info.rawValue && !said.contains(a.kind)
                && !(w != nil && w!.kind != .transfer)
                && !(a.kind == .platformChange && a.hasLeg && Int(a.leg) == first)
        }.max { $0.severity.rawValue < $1.severity.rawValue }
        return RowNotes(cancelled: j.cancelled, flag: flag, alert: alert)
    }

    // MARK: Alerts

    /// What the timeline already says at its step, by the live times: a tight or missed change, a changed platform,
    /// a delay, a walk beyond the maximum walk.
    static let saidInPlace: Set<Kante_V1_AlertKind> = [
        .tightChange,
        .missedConnection,
        .platformChange,
        .delay,
        .longWalk
    ]

    /// The walk leg an alert is about, if it is about one.
    static func walkOf(_ j: Kante_V1_Journey, _ a: Kante_V1_JourneyAlert) -> Kante_V1_Walk? {
        guard a.hasLeg, Int(a.leg) < j.legs.count else { return nil }
        return j.legs[Int(a.leg)].walkLeg
    }

    /// The engine's alerts the sheet shows at the top of the journey: a warning or worse that no step says by itself.
    static func topAlerts(_ j: Journey) -> [Kante_V1_JourneyAlert] {
        j.alerts.filter { a in
            a.severity.rawValue > Kante_V1_AlertSeverity.info.rawValue && !saidInPlace.contains(a.kind) && a
                .kind != .cancelled
                && walkOf(j.api, a) == nil
        }.sorted { $0.severity.rawValue > $1.severity.rawValue }
    }

    /// The alerts about this walk that the sheet says at the walk.
    static func walkAlerts(_ j: Journey, _ w: Kante_V1_Walk) -> [Kante_V1_JourneyAlert] {
        j.alerts.filter { a in
            guard !saidInPlace.contains(a.kind), let other = walkOf(j.api, a) else { return false }
            return other.dep == w.dep && other.arr == w.arr && other.kind == w.kind && other.durationS == w.durationS
        }
    }

    // MARK: Walks

    /// What a walk has in it, as the engine counts it: "30 steps up", "2 escalators", "lift".
    static func walkFeatures(_ w: Kante_V1_Walk) -> [String] {
        WalkParts.features(
            up: Int(w.stairsUp),
            down: Int(w.stairsDown),
            escalators: Int(w.escalators),
            lifts: Int(w.lifts)
        )
    }

    /// Said where every part of the walk is the engine's, none a guess, and it has an escalator or lift or the
    /// traveller asked for step-free ways.
    static func isStepFree(_ w: Kante_V1_Walk, stepFreeAsked: Bool) -> Bool {
        w.stepFree && !w.approximate && (w.escalators + w.lifts > 0 || stepFreeAsked)
    }

    /// A walk whose step-free access could not be checked (step-free ways were asked for; some of it is a straight
    /// line or a guess where no way is mapped).
    static func stepFreeUnknown(_ w: Kante_V1_Walk, stepFreeAsked: Bool) -> Bool {
        stepFreeAsked && (w.approximate || w.hasApproxStart || w.hasApproxEnd)
    }
    static var stepFreeUnknownText: String {
        String(localized: "Step-free access not checked: part of this walk is not mapped")
    }

    /// A change with less time than the timetable's official change time there (seconds between getting off and the
    /// next departure) → "Shorter than the official 6 min change time here"; "" otherwise.
    static func officialShort(waitS: Int?, officialMinS: UInt32?) -> String {
        guard let waitS, let officialMinS, officialMinS > 0, waitS < Int(officialMinS) else { return "" }
        return String(
            localized: "Shorter than the official \(Int((Double(officialMinS) / 60).rounded(.up))) min change time here"
        )
    }

    /// The walk to the first stop: how early that gets you there ("to be there 3 min early") when it is a minute or
    /// more; "" otherwise.
    static func earlyText(walkArrival: UInt32?, rideDeparture: UInt32?) -> String {
        guard let walkArrival, let rideDeparture else { return "" }
        let s = Int(rideDeparture) - Int(walkArrival)
        return s >= 60 ? String(localized: "to be there \(SwissTime.shortDuration(s / 60 * 60)) early") : ""
    }

    // MARK: Rides

    /// Boarding without steps at a stop, as the stop register has it, for a traveller who asked for step-free ways.
    static func access(_ a: Kante_V1_QuayAccess) -> (text: String, ok: Bool)? {
        switch a {
        case .autonomous: return (String(localized: "Step-free boarding"), true)
        case .assisted: return (String(localized: "Boarding with staff help"), false)
        case .assistedOnNotice: return (String(localized: "Boarding help must be booked ahead"), false)
        case .notAccessible: return (String(localized: "Not wheelchair accessible"), false)
        default: return nil
        }
    }

    /// A ride that runs every so often rather than to a timetable.
    static func headwayText(_ ride: JourneyRide) -> String {
        guard let h = ride.headwayS else { return "" }
        return String(localized: "Runs about every \(SwissTime.shortDuration(Int(h))); times are approximate")
    }

    /// "Stay on board, it goes on as [S5] → Neuchâtel" for each leg the vehicle goes on as another line or place.
    static func continuesText(_ ride: JourneyRide) -> [String] {
        ride.continuations
            .map {
                "\(String(localized: "Stay on board, it goes on as")) \(ShownLine($0.line, to: $0.headsign).label) → \($0.headsign)"
            }
    }

    // MARK: The leeway (apps/web/src/app/leeway.ts)

    /// Another way to do a ride, as a row shows it.
    struct Way: Sendable {
        enum Kind: Sendable { case ride, stay, walk }
        var kind: Kind
        var line: ShownLine?
        var board: String?
        var alight: String?
        var walkS: Int
        var dep: UInt32
        var arr: UInt32
    }

    /// The ride's other ways; none for a ride you stay seated on into the next (the engine has none for those).
    static func otherWays(_ ride: JourneyRide) -> [Way] {
        guard ride.legs.count == 1 else { return [] }
        return ride.legs[0].otherWays.map { w in
            let base = (walkS: Int(w.walkS), dep: w.dep, arr: w.arr)
            switch w.way {
            case .ride(let r)?:
                return Way(
                    kind: .ride,
                    line: ShownLine(r.line, to: r.headsign),
                    board: r.board.quay.stationName,
                    alight: r.alight.quay.stationName,
                    walkS: base.walkS,
                    dep: base.dep,
                    arr: base.arr
                )
            case .stay(let s)?:
                return Way(kind: .stay, line: ShownLine(s.line, to: s.headsign), alight: s.alight.quay.stationName,
                           walkS: base.walkS, dep: base.dep, arr: base.arr)
            default:
                return Way(kind: .walk, walkS: base.walkS, dep: base.dep, arr: base.arr)
            }
        }
    }

    /// The stops where the change from this ride to the next works, other than the planned one (the engine says so
    /// where it works at two): "Also at Bern, Olten".
    static func otherChangeStops(_ ride: JourneyRide) -> [Kante_V1_ChangeStop] {
        guard let last = ride.legs.last else { return [] }
        let all = last.changeStops
        guard all.filter({ $0.planned || $0.spareS >= 0 }).count > 1 else { return [] }
        return all.filter { !$0.planned && $0.spareS >= 0 }
    }
}
