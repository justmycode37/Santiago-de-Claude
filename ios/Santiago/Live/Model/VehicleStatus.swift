import CoreLocation
import Foundation

// What the card of a vehicle says about it (src/app/vehicle-follow.ts `frame`, `elsewhere`), and the camera on it.

nonisolated enum VehicleStatus {
    enum Failure: Sendable { case off, down, refused }

    struct Known: Sendable {
        /// The vehicle as the live map has it, and for how long nothing new has come of it (s).
        var vehicle: Kante_V1_Vehicle?
        var age = 0.0
        /// Its trip, and when that came.
        var trip: Kante_V1_Trip?
        var tripAt = 0.0
        var failure: Failure?
        /// The stop it is looked at from (a departure): said with its time where the vehicle is nowhere.
        var board: UInt32?
        /// A moment ago it was opened.
        var isNew = false
    }
    struct Said: Sendable, Equatable {
        var text: String
        /// Where it is by its times, when the live map does not have it.
        var place: CLLocationCoordinate2D?
        static func == (a: Said, b: Said) -> Bool { a.text == b.text && a.place?.latitude == b.place?.latitude && a.place?.longitude == b.place?.longitude }
    }
    static let pausedS = 120.0

    static func said(_ k: Known, now: Double) -> Said {
        if let v = k.vehicle {
            let how = k.age > 0 ? String(localized: "Live updates paused") : LiveText.honesty(v.liveInfo, .init(basis: v.basis), detailed: false).text
            return Said(text: [how, v.nextStop.isEmpty ? "" : String(localized: "Next stop: \(v.nextStop)")].filter { !$0.isEmpty }.joined(separator: " · "))
        }
        if k.isNew { return Said(text: String(localized: "Looking for it…")) }
        let call = k.board.flatMap { b in k.trip?.calls.first { $0.seq == b } }
        guard let trip = k.trip else {
            switch k.failure {
            case .off: return Said(text: String(localized: "Live updates unavailable"))
            case .down: return Said(text: String(localized: "The live data isn’t answering"))
            case .refused: return Said(text: String(localized: "No live data for this trip"))
            case nil: return Said(text: String(localized: "Looking for it…"))
            }
        }
        func at(_ text: String) -> Said {
            guard let call, let t = call.liveDep else { return Said(text: text) }
            return Said(text: String(localized: "\(text); at \(call.stopName) \(Guidance.clock(Double(t)))"))
        }
        if trip.cancelled { return Said(text: String(localized: "Cancelled today")) }
        guard trip.hasPosition else { return at(String(localized: "No position for it in the live data")) }
        if now - k.tripAt >= pausedS { return at(String(localized: "Live updates paused")) }
        switch trip.position.state {
        case .beforeStart:
            guard let first = trip.calls.first else { return Said(text: String(localized: "Not on its way yet")) }
            let text = first.liveDep.map { String(localized: "Not on its way yet: starts from \(first.stopName) at \(Guidance.clock(Double($0)))") } ?? String(localized: "Not on its way yet: starts from \(first.stopName)")
            return call == nil || call?.stopName == first.stopName ? Said(text: text) : at(text)
        case .ended: return Said(text: String(localized: "This trip has ended"))
        default:
            guard let p = TripVehicle.advance(trip.position, calls: trip.calls, tNow: now), let place = point(p, of: trip) else { return at(String(localized: "No position for it in the live data")) }
            let how = LiveText.honesty(trip.liveInfo, .init(basis: p.basis), detailed: false).text
            return Said(text: how.isEmpty ? String(localized: "Approximate position") : how, place: place)
        }
    }

    /// Where a position is on its trip's way.
    static func point(_ p: AdvancedPosition, of trip: Kante_V1_Trip) -> CLLocationCoordinate2D? {
        guard let i = trip.calls.firstIndex(where: { Int($0.seq) == p.seq }) else { return nil }
        let path = Polyline.decode(trip.path), at = trip.pathAt.map(Int.init), here = trip.calls[i].quay.pos.coordinate
        func on(_ k: Int) -> Int? { at.indices.contains(k) && path.indices.contains(at[k]) ? at[k] : nil }
        if p.state == .at { return on(i).map { path[$0] } ?? here }
        guard let next = p.nextSeq, let j = trip.calls.firstIndex(where: { Int($0.seq) == next }), j > i else { return nil }
        if let a = on(i), let b = on(j), b > a { return LiveLine(Array(path[a...b])).point(atShare: p.frac) }
        return LiveLine([here, trip.calls[j].quay.pos.coordinate]).point(atShare: p.frac)
    }

    /// How full it is where it calls next, of the calls that say so (first class, second class).
    static func occupancy(_ trip: Kante_V1_Trip, from seq: UInt32) -> Kante_V1_Occupancy? {
        trip.calls(from: seq).first { $0.hasOccupancy && ($0.occupancy.first != .unspecified || $0.occupancy.second != .unspecified) }?.occupancy
    }
}

/// The camera on a vehicle: aimed a little ahead of it, by how fast it goes on the map, so that it stays in the middle while the
/// camera is on its way.
nonisolated struct VehicleCam: Sendable {
    static let zoom = 16.0, firstS = 0.9, everyS = 0.3, glideS = 0.52, jumpKm = 0.3

    private var last: (p: CLLocationCoordinate2D, t: Double)?
    private var velocity = (lat: 0.0, lon: 0.0)
    private var isFirst = true, next = 0.0
    init() {}

    struct Move: Sendable { var center: CLLocationCoordinate2D; var isFirst: Bool }

    /// `t`: seconds of a clock that only goes on. Where to move to, when it is time to.
    mutating func follow(_ p: CLLocationCoordinate2D, at t: Double) -> Move? {
        if let l = last, t > l.t {
            let dt = t - l.t, a = min(1, dt / 0.25)
            if LiveGeo.distKm(l.p, p) > Self.jumpKm { velocity = (0, 0) } else {
                velocity.lat += ((p.latitude - l.p.latitude) / dt - velocity.lat) * a
                velocity.lon += ((p.longitude - l.p.longitude) / dt - velocity.lon) * a
            }
        }
        last = (p, t)
        guard isFirst || t >= next else { return nil }
        defer { isFirst = false }
        next = t + (isFirst ? Self.firstS + 0.05 : Self.everyS)
        return isFirst ? Move(center: p, isFirst: true) : Move(center: .init(latitude: p.latitude + velocity.lat * Self.glideS, longitude: p.longitude + velocity.lon * Self.glideS), isFirst: false)
    }
    /// The app was away: from here on anew.
    mutating func resume() { (last, next, velocity) = (nil, 0, (0, 0)) }
}

nonisolated extension QuayInfo {
    /// A stop of a trip that is no ride of a journey: what the engine says of its platform.
    init(_ stop: Kante_V1_StopCall, line: ShownLine) {
        let own = stop.quay.hasSectors ? stop.quay.sectors : "", parsed = QuayText.split(stop.quay.label + own), num = !own.isEmpty && parsed.sectors.isEmpty ? stop.quay.label : parsed.num
        let plan = stop.hasPlannedLabel ? QuayText.split(stop.plannedLabel).num : ""
        (label, sectors, word, station) = (num, parsed.sectors.isEmpty ? own : parsed.sectors, QuayText.noun(for: line), stop.stopName)
        (edge, travel, planned) = (nil, nil, !plan.isEmpty && plan != num ? plan : nil)
    }
}
