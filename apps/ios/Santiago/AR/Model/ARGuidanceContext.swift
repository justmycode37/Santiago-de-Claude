import CoreLocation
import Foundation

/// What the AR camera needs to know about a journey: its rides still to come and where it ends. The journey screens
/// build it (from the plan) and put it in `AppModel.arContext` before opening the camera; nil opens it in Scan mode,
/// which reads any stop sign or vehicle display in view and says what it recognised.
nonisolated struct ARGuidanceContext: Hashable, Sendable {
    /// One ride of the journey.
    struct Ride: Hashable, Sendable {
        /// As the vehicle's display shows it: "9", "S7", "IR 15".
        var line: String
        /// Its headsign.
        var destination: String
        /// "bus", "tram", "train", "boat", "cable car" (ModeWord's words).
        var mode: String = "bus"
        var vias: [String] = []
        /// The engine's trip, to find this run on the live board (Kante `Due`) and the banner's times.
        var tripID: String?
        var serviceDate: String?
        /// The train number, when it has one (for Kante `Match`).
        var number: String?

        var boardingStopName: String
        /// The engine's station id or a UIC number, for the live board.
        var boardingStopID: String?
        var boardingLatitude: Double
        var boardingLongitude: Double
        /// The boarding point (quay id or SLOID) and its label ("7", "B").
        var quayID: String?
        var quayLabel: String?
        /// "Platform", "Bay", "Pier" …
        var quayNoun: String?
        /// Planned or expected departure.
        var departure: Date?

        var alightStopName: String
        var alightStopID: String?
        var alightLatitude: Double
        var alightLongitude: Double
        var arrival: Date?
        /// The stops between, in order (a vehicle showing one of them is a short turn).
        var stopsBetween: [String] = []
        /// Every call after boarding, the last one where the traveller gets off: to say how many stops are left. Empty: not told.
        var calls: [Call] = []

        struct Call: Hashable, Sendable {
            var latitude: Double
            var longitude: Double
            var arrival: Date?
            var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
        }

        var boardingCoordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(
            latitude: boardingLatitude,
            longitude: boardingLongitude
        ) }
        var alightCoordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(
            latitude: alightLatitude,
            longitude: alightLongitude
        ) }

        /// "Bay B", "Platform 7", or the stop's name.
        var boardingPointName: String {
            if let quayLabel, !quayLabel.isEmpty {
                switch quayNoun {
                case "Bay": return String(localized: "Bay \(quayLabel)")
                case "Pier": return String(localized: "Pier \(quayLabel)")
                default: return String(localized: "Platform \(quayLabel)")
                }
            }
            return boardingStopName
        }

        /// The way on foot to where it is boarded, as planned; empty: none, or not to the place it leaves from now.
        var approach: [Point] = []
        /// False after it moved to another platform whose place is not known yet: then there is no way and no distance to give.
        var boardingKnown = true

        var isRail: Bool { mode == "train" }

        /// The rider's own run as the live board has it: when it leaves now and from where. True: it leaves from another platform or
        /// bay than so far, and everything about the old one is over.
        mutating func follow(_ run: BoardEntry) -> Bool {
            if let dep = run.dep.map(Date.init(timeIntervalSince1970:)) {
                // it gets everywhere as much later as it leaves here, until on board the trip itself says
                if let old = departure, dep != old {
                    let later = dep.timeIntervalSince(old)
                    arrival = arrival?.addingTimeInterval(later)
                    for k in calls.indices { calls[k].arrival = calls[k].arrival?.addingTimeInterval(later) }
                }
                departure = dep
            }
            guard let quay = run.quayID, !quay.isEmpty, let old = quayID, quay != old else { return false }
            quayID = quay
            quayLabel = run.quayLabel.flatMap { $0.isEmpty ? nil : $0 }
            approach = []
            boardingKnown = false
            return true
        }

        /// Where that platform is.
        mutating func board(at c: CLLocationCoordinate2D) {
            (boardingLatitude, boardingLongitude, boardingKnown) = (c.latitude, c.longitude, true)
        }

        /// How many stops are left, the one to get off at included: by where GPS has the traveller between them, else by their times.
        func stopsLeft(now: Date, at here: CLLocationCoordinate2D?) -> Int? {
            guard !calls.isEmpty else { return nil }
            if let here {
                let way = [boardingCoordinate] + calls.map(\.coordinate)
                var best = (off: Double.infinity, left: calls.count)
                for (i, (a, b)) in zip(way, way.dropFirst()).enumerated() {
                    let q = LiveGeo.project(here, onSegment: a, b)
                    // (at a stop, within 50 m of it, is past it)
                    if q.d < best.off { best = (
                        q.d,
                        calls.count - i - ((1 - q.t) * GuidanceMath.distance(a, b) <= 50 ? 1 : 0)
                    ) }
                }
                return best.left
            }
            guard calls.allSatisfy({ $0.arrival != nil }) else { return nil }
            return calls.filter { $0.arrival! > now }.count
        }

        /// What the vehicle labels compare with.
        var rideToBoard: RideToBoard {
            RideToBoard(
                line: line,
                destination: destination,
                vias: vias,
                mode: mode,
                tripID: tripID,
                serviceDate: serviceDate,
                quayID: quayID,
                quayLabel: quayLabel,
                stopsBefore: stopsBetween,
                dep: departure?.timeIntervalSince1970
            )
        }
    }

    struct Point: Hashable, Sendable {
        var latitude: Double
        var longitude: Double
        var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
    }

    /// Which journey this is (the engine's id): the live tracking may be following another one.
    var journeyID: String?
    /// The way of the last walk, as planned.
    var lastWalk: [Point] = []
    /// The rides still to come, in order.
    var rides: [Ride]
    var destinationName: String
    var destinationLatitude: Double?
    var destinationLongitude: Double?

    var destinationCoordinate: CLLocationCoordinate2D? {
        guard let destinationLatitude, let destinationLongitude else { return nil }
        return CLLocationCoordinate2D(latitude: destinationLatitude, longitude: destinationLongitude)
    }
}

/// Where on the journey the traveller is, as the AR camera guides it.
nonisolated enum ARPhase: Equatable, Sendable {
    /// Find the stop and the vehicle of ride `index`.
    case board(Int)
    /// On ride `index`: where to get off.
    case ride(Int)
    /// The last walk, to the destination.
    case walk
    case arrived

    /// Changes when the guidance must start afresh (another ride, the last walk, there).
    var key: String {
        switch self {
        case .board(let i): return "board|\(i)"
        case .ride(let i): return "ride|\(i)"
        case .walk: return "walk"
        case .arrived: return "arrived"
        }
    }

    /// A ride counts as boarded once GPS has the traveller more than this far from its stop after it left (or about
    /// to), or, without a usable position, two minutes after it left: someone still on the platform keeps the search.
    static let boardedAwayM = 150.0
    static let boardedWithoutGPSS = 120.0
    /// Within this of the destination: there.
    static let arrivedM = 25.0
    /// A position good enough to decide by.
    static let usableAccuracyM = 50.0
    /// A ride is over this long after its arrival (unless GPS still has the traveller on its stop), with or without a
    /// fix, so a fix that comes and goes on a late train does not switch the phase back and forth.
    static let arrivalGraceS = 300.0
    /// A fix older than this counts as none (underground the last fix is the platform's, for as long as the ride lasts).
    static let maxFixAgeS = 45.0

    /// A fix good and new enough to decide by. `offset`: the app's clock against the phone's (AppClock).
    static func usable(_ l: CLLocation?, now: Date, offset: Double = 0) -> CLLocationCoordinate2D? {
        guard let l, l.horizontalAccuracy >= 0, l.horizontalAccuracy <= usableAccuracyM,
              now.timeIntervalSince(l.timestamp) - offset <= maxFixAgeS else { return nil }
        return l.coordinate
    }

    /// Where the traveller is now. `location`: the latest fix, nil without one. `waiting`: the ride whose own run the live board has
    /// coming or standing at the stop right now: nobody can be on it, however late it is.
    static func of(_ c: ARGuidanceContext, now: Date, location: CLLocation?, waiting: Int? = nil,
                   offset: Double = 0) -> ARPhase
    {
        let fix = usable(location, now: now, offset: offset)
        if let fix, let dest = c.destinationCoordinate, GuidanceMath.distance(fix, dest) <= arrivedM { return .arrived }
        for (i, r) in c.rides.enumerated() {
            if i == waiting { return .board(i) }
            let finished: Bool
            if let fix {
                let atEnd = GuidanceMath.distance(fix, r.alightCoordinate) <= 80
                let left = r.departure.map { now.timeIntervalSince($0) > -60 } ?? true
                // got off there; or long past its arrival and not still at its stop
                let past = r.arrival.map { now.timeIntervalSince($0) > arrivalGraceS } ?? false
                finished = (atEnd && left) || (past && GuidanceMath.distance(fix, r.boardingCoordinate) > boardedAwayM)
            } else {
                finished = r.arrival.map { now.timeIntervalSince($0) > arrivalGraceS } ?? false
            }
            if finished { continue }
            let boarded: Bool
            if let fix {
                let away = GuidanceMath.distance(fix, r.boardingCoordinate) > boardedAwayM
                // without a departure time, being well away from the stop is enough
                boarded = away && (r.departure.map { now.timeIntervalSince($0) > -60 } ?? true)
            } else {
                boarded = r.departure.map { now.timeIntervalSince($0) > boardedWithoutGPSS } ?? false
            }
            return boarded ? .ride(i) : .board(i)
        }
        return c.destinationCoordinate == nil ? .arrived : .walk
    }
}
