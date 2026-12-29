import CoreLocation
import Foundation

nonisolated extension ARGuidanceContext {
    /// The AR camera's context for a planned journey (the engine's `Journey`): its rides from now on and where it ends.
    /// A ride the traveller stays seated into (`stay_on_board`) continues the one before. `now`: rides that have
    /// already ended are left out.
    init(journey: Kante_V1_Journey, destinationName: String? = nil, now: Date = AppClock.now) {
        var rides: [Ride] = []
        var lastWalkEnd: Kante_V1_WalkPoint?
        var lastWalkDoor: Kante_V1_Coord?
        // the way of the walk since the last ride
        var way: [Point] = []
        for leg in journey.legs {
            switch leg.kind {
            case .ride(let r)?:
                lastWalkEnd = nil
                lastWalkDoor = nil
                defer { way = [] }
                if r.stayOnBoard, var prev = rides.popLast() {
                    prev.stopsBetween += [prev.alightStopName] + r.intermediate.map(Self.stopName)
                    prev.calls += Self.calls(r)
                    prev.alightStopName = Self.stopName(r.to)
                    prev.alightStopID = r.to.quay.stationID.nilIfEmpty
                    prev.alightLatitude = r.to.quay.pos.coordinate.latitude
                    prev.alightLongitude = r.to.quay.pos.coordinate.longitude
                    prev.arrival = r.to.hasArr ? Date(kante: r.to.arr) : prev.arrival
                    rides.append(prev)
                } else {
                    var ride = Self.ride(r)
                    ride.approach = way
                    rides.append(ride)
                }
            case .walk(let w)?:
                lastWalkEnd = w.to
                // (a straight line where no way was found is no way)
                way = w.approximate ? [] : Polyline.decode(w.geometry).map { Point(
                    latitude: $0.latitude,
                    longitude: $0.longitude
                ) }
                lastWalkDoor = w.hasDoor && !w.door.pos.isZero ? w.door.pos : nil
            case nil:
                break
            }
        }
        let upcoming = rides.filter { r in r.arrival.map { $0 > now } ?? true }
        let end = lastWalkDoor ?? lastWalkEnd?.pos ?? rides.last.map { Kante_V1_Coord(CLLocationCoordinate2D(
            latitude: $0.alightLatitude,
            longitude: $0.alightLongitude
        )) }
        let name = destinationName ?? lastWalkEnd?.name.nilIfEmpty ?? rides.last?
            .alightStopName ?? String(localized: "your destination")
        self.init(rides: upcoming, destinationName: name,
                  destinationLatitude: end.map { $0.coordinate.latitude },
                  destinationLongitude: end.map { $0.coordinate.longitude })
        journeyID = journey.id.nilIfEmpty
        lastWalk = way
    }

    private static func calls(_ r: Kante_V1_RideLeg) -> [Ride.Call] {
        (r.intermediate + [r.to]).map { c in
            let p = c.quay.pos.coordinate
            return Ride.Call(latitude: p.latitude, longitude: p.longitude,
                             arrival: c.hasArr ? Date(kante: c.arr) : c.hasAimedArr ? Date(kante: c.aimedArr) : c
                                 .hasDep ? Date(kante: c.dep) : nil)
        }
    }

    private static func stopName(_ c: Kante_V1_StopCall) -> String {
        c.quay.stationName
    }

    private static func ride(_ r: Kante_V1_RideLeg) -> Ride {
        let mode = ModeWord(r.line.mode)
        let modeWord: String
        switch mode {
        case .rail, .rack: modeWord = "train"
        case .boat: modeWord = "boat"
        case .funicular, .cableway: modeWord = "cable car"
        case .metro: modeWord = "metro"
        case .tram: modeWord = "tram"
        default: modeWord = "bus"
        }
        let noun: String
        switch r.from.quay.noun {
        case .track: noun = "Platform"
        case .pier: noun = "Pier"
        case .bay, .edge: noun = "Bay"
        default: noun = mode == .rail || mode == .rack ? "Platform" : mode == .boat ? "Pier" : "Bay"
        }
        let from = r.from.quay, to = r.to.quay
        return Ride(line: r.line.name, destination: r.headsign, mode: modeWord, tripID: r.tripID.nilIfEmpty,
                    serviceDate: r.serviceDate.nilIfEmpty, number: r.hasNumber ? r.number : nil,
                    boardingStopName: from.stationName, boardingStopID: from.stationID.nilIfEmpty,
                    boardingLatitude: from.pos.coordinate.latitude, boardingLongitude: from.pos.coordinate.longitude,
                    quayID: from.id.nilIfEmpty, quayLabel: from.label.nilIfEmpty, quayNoun: noun,
                    departure: r.from
                        .hasDep ? Date(kante: r.from.dep) : (r.from.hasAimedDep ? Date(kante: r.from.aimedDep) : nil),
                    alightStopName: to.stationName, alightStopID: to.stationID.nilIfEmpty,
                    alightLatitude: to.pos.coordinate.latitude, alightLongitude: to.pos.coordinate.longitude,
                    arrival: r.to
                        .hasArr ? Date(kante: r.to.arr) : (r.to.hasAimedArr ? Date(kante: r.to.aimedArr) : nil),
                    stopsBetween: r.intermediate.map(stopName), calls: calls(r))
    }
}

fileprivate extension String {
    nonisolated var nilIfEmpty: String? { isEmpty ? nil : self }
}
