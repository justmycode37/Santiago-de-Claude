import CoreLocation
import Foundation

/// A journey as lines and points on the map (apps/web/src/app/journey-map.ts): each ride along the way the engine laid its
/// trip onto the rails and roads (else straight through its stops), each walk along its routed path.
nonisolated struct JourneySegment: Sendable {
    enum Kind: Sendable {
        case ride(JourneyRide)
        case walk(Kante_V1_Walk)
    }
    /// The part's place among the journey's parts.
    var index: Int
    var kind: Kind
    var coordinates: [CLLocationCoordinate2D]
    /// A walk that is only a straight line (the engine found no path), or one whose ends are a guess.
    var approximate: Bool

    /// A ride's stops with a position: where it is boarded, stopped at and left.
    var stops: [(name: String, coordinate: CLLocationCoordinate2D, time: UInt32?)] {
        guard case .ride(let r) = kind else { return [] }
        return r.stops.map { ($0.stopName, $0.quay.pos.coordinate, $0.expectedDep ?? $0.expectedArr) }
    }
}

nonisolated enum JourneyGeometry {
    static func segments(of journey: Journey) -> [JourneySegment] {
        journey.parts.enumerated().compactMap { i, part in
            switch part {
            case .ride(let r):
                return JourneySegment(index: i, kind: .ride(r), coordinates: ridePath(r), approximate: false)
            case .walk(let w):
                let path = Polyline.decode(w.geometry)
                let straight = path.count < 2
                let coords = straight ? [w.from.pos.coordinate, w.to.pos.coordinate]
                    .filter { !$0.isZeroCoordinate } : path
                guard coords.count > 1 else { return nil }
                return JourneySegment(
                    index: i,
                    kind: .walk(w),
                    coordinates: coords,
                    approximate: w.approximate || straight
                )
            }
        }
    }

    /// The way a ride's vehicle takes, from the engine, joined across the trips it goes on as; straight through the
    /// stops where a leg has none.
    static func ridePath(_ r: JourneyRide) -> [CLLocationCoordinate2D] {
        var out: [CLLocationCoordinate2D] = []
        for leg in r.legs {
            var way = Polyline.decode(leg.path)
            if way.count < 2 { way = Polyline.decode(leg.geometry) }
            if way.count < 2 {
                way = ([leg.from] + leg.intermediate.filter { !$0.skipped } + [leg.to]).map { $0.quay.pos.coordinate }
                    .filter { !$0.isZeroCoordinate }
            }
            // a trip the vehicle goes on as starts where the one before ended
            if let last = out.last, let first = way.first, last.latitude == first.latitude,
               last.longitude == first.longitude { way.removeFirst() }
            out.append(contentsOf: way)
        }
        return out
    }

    /// Which points of that way (`ridePath`) its stops are, and where one boards there today; nil where a leg does not say.
    static func rideStops(_ r: JourneyRide) -> [(index: Int, place: CLLocationCoordinate2D)]? {
        var out: [(index: Int, place: CLLocationCoordinate2D)] = [], count = 0, last: CLLocationCoordinate2D?
        for (n, leg) in r.legs.enumerated() {
            let way = Polyline.decode(leg.path), at = leg.pathAt.map(Int.init),
                calls = [leg.from] + leg.intermediate + [leg.to]
            guard way.count > 1, at.count == calls.count, at.allSatisfy(way.indices.contains) else { return nil }
            let base = count -
                (last.map { $0.latitude == way[0].latitude && $0.longitude == way[0].longitude } ?? false ? 1 : 0)
            for (i, c) in zip(at, calls) {
                // (the ride's own stops know a platform that was changed since)
                let c = r.seqIndex[n][c.seq].map { r.stops[$0] } ?? c
                if !c.skipped, c.quay.hasPos, base + i > (out.last?.index ?? -1) { out.append((
                    base + i,
                    c.quay.pos.coordinate
                )) }
            }
            (count, last) = (base + way.count, way.last)
        }
        return out
    }

    /// Every point of the journey, to fit the map to it.
    static func coordinates(of journey: Journey) -> [CLLocationCoordinate2D] {
        segments(of: journey).flatMap(\.coordinates)
    }

    /// The part of the map (centre and span in degrees) that shows the points with `bottom` of its height kept free
    /// for the sheet: the points sit in the upper part.
    static func region(_ coords: [CLLocationCoordinate2D], bottom: Double = 0.4,
                       margin: Double = 1.35) -> (center: CLLocationCoordinate2D, latSpan: Double, lonSpan: Double)?
    {
        guard let first = coords.first else { return nil }
        var minLat = first.latitude, maxLat = first.latitude, minLon = first.longitude, maxLon = first.longitude
        for c in coords {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
        }
        // never closer than a street or two
        let lat = max((maxLat - minLat) * margin, 0.004), lon = max((maxLon - minLon) * margin, 0.004)
        // the visible part is (1 - bottom) of the height: widen the span so the points fit in it
        let spanLat = lat / max(0.3, 1 - bottom)
        let centerLat = (minLat + maxLat) / 2 - (spanLat - lat) / 2
        return (CLLocationCoordinate2D(latitude: centerLat, longitude: (minLon + maxLon) / 2), spanLat, lon)
    }
}

nonisolated extension CLLocationCoordinate2D {
    var isZeroCoordinate: Bool { latitude == 0 && longitude == 0 }
}
