import CoreLocation
import Foundation

// From a step of the sheet to its place on the map, and the journey as an entry of the calendar.

nonisolated extension JourneyTimeline {
    /// The part of the journey (`Journey.parts`, what the map fades and keeps) a step is; nil for a change without a walk.
    func part(ofStep i: Int) -> Int? {
        guard steps.indices.contains(i) else { return nil }
        let isRide = steps[i].kind == .ride
        return journey.parts.indices.first { p in (journey.parts[p].ride != nil) == isRide && place(part: p, kmIn: 0)?.i == i }
    }

    /// What the map shows of a step: a ride's way, a walk's, or where a change gets off and on.
    func coordinates(ofStep i: Int) -> [CLLocationCoordinate2D] {
        guard steps.indices.contains(i) else { return [] }
        let st = steps[i]
        if st.kind == .ride { return st.path }
        let line = st.lines.flatMap { $0 }
        return line.isEmpty ? [st.off, st.on, st.end].compactMap { $0 } : line
    }

    /// The nearest the map goes for a ride or a journey with one, and for a walk.
    static let rideZoom = 15.5, walkZoom = 17.0
    func nearest(ofStep i: Int) -> Double { steps.indices.contains(i) && steps[i].kind == .ride ? Self.rideZoom : Self.walkZoom }

    /// The trip a ride's vehicle runs as now ("tripID|serviceDate"): the leg under way, else the first. nil where it is not to be had.
    func vehicle(ofRide n: Int, now: Double) -> String? {
        guard rides.indices.contains(n), !rides[n].cancelled else { return nil }
        let legs = rides[n].legs, leg = legs.last { ($0.from.live(arrival: false) ?? .infinity) <= now } ?? legs[0]
        return leg.tripID.isEmpty ? nil : "\(leg.tripID)|\(leg.serviceDate)"
    }

    /// The journey for the calendar: from the first departure (or the walk to it) to the arrival.
    func event(from start: String) -> JourneyEvent {
        let lines = rides.map { r in
            let at = { (c: Kante_V1_StopCall, arrival: Bool) in
                "\(SwissTime.clock(UInt32(max(0, c.live(arrival: arrival) ?? 0)))) \(c.stopName)" + (QuayText.title(c, line: r.line).map { ", \($0)" } ?? "")
            }
            return "\(r.line.label) → \(r.headsign)\n\(at(r.from, false))\n\(at(r.to, true))"
        }
        return JourneyEvent(title: "\(JourneyEnd.shown(start)) → \(JourneyEnd.shown(destination))", start: Date(timeIntervalSince1970: self.start), end: Date(timeIntervalSince1970: max(self.end, self.start + 60)),
                            location: rides.first?.from.stopName ?? JourneyEnd.shown(start), notes: lines.joined(separator: "\n\n"))
    }
}

nonisolated struct JourneyEvent: Identifiable, Hashable, Sendable {
    var title: String
    var start: Date
    var end: Date
    var location: String
    var notes: String
    var id: String { "\(title)|\(start.timeIntervalSince1970)" }
}

/// How full a train is expected to be: 1 low, 2 moderate, 3 high.
nonisolated enum Crowding {
    static func level(_ o: Kante_V1_OccupancyLevel) -> Int? {
        switch o { case .low: return 1; case .medium: return 2; case .high: return 3; default: return nil }
    }
    static func word(_ level: Int) -> String {
        level <= 1 ? String(localized: "low", comment: "crowding") : level == 2 ? String(localized: "moderate", comment: "crowding") : String(localized: "high", comment: "crowding")
    }
    static func text(_ level: Int) -> String { String(localized: "Crowding \(word(level))") }
    /// The fullest second class of the rides still to board, where it is high: that helps to choose. (The ride itself says the rest.)
    static func row(_ rides: [JourneyRide]) -> Int? {
        rides.compactMap { r in r.from.hasOccupancy ? level(r.from.occupancy.second) : nil }.max().flatMap { $0 >= 3 ? $0 : nil }
    }
}
