import CoreLocation
import Foundation

/// One end of a walk through a station, as the journey screens know it.
nonisolated enum Station3DPoint: Hashable, Sendable {
    /// A platform or stop edge ("7", "7A-D", "Kante H"); `uic` the stop's number or the engine's station id.
    case platform(uic: String?, ref: String, sector: String? = nil)
    /// A way in or out, by name ("Bahnhofplatz").
    case entrance(String)
    /// A position, on a level when it is known.
    case coordinate(latitude: Double, longitude: Double, level: Double? = nil)

    func endpoint(in model: Station3D.Model) -> StationRouter.Endpoint {
        switch self {
        case .platform(let uic, let ref, let sector):
            return .stop(StationRouter.StopRef(uic: uic.flatMap(Station3DCatalog.uic(of:)) ?? uic, ref: ref, sector: sector))
        case .entrance(let name):
            return .entrance(name)
        case .coordinate(let lat, let lon, let level):
            return .position(model.toLocal(CLLocationCoordinate2D(latitude: lat, longitude: lon)), level: level)
        }
    }
}

/// The train of a ride at the platform the walk leads to (`board`) or starts from (`alight`).
nonisolated struct Station3DTrain: Hashable, Sendable {
    enum Role: String, Hashable, Sendable { case board, alight }
    var role: Role
    /// Both ends of the ride (so the coach is chosen once for the whole ride), the operator, train number and day.
    var ride: CoachPlan.Ride
    /// "IC 8", "S31".
    var line: String
    var headsign: String
    /// When it leaves the boarding stop (for the occupancy forecast).
    var departure: Date?

    init(role: Role, ride: CoachPlan.Ride, line: String = "", headsign: String = "", departure: Date? = nil) {
        self.role = role; self.ride = ride; self.line = line; self.headsign = headsign; self.departure = departure
    }

    /// The end the view shows.
    var end: CoachPlan.RideEnd { role == .board ? ride.board : ride.alight }
}

/// What the journey screens hand the 3D station view: the station, the walk's two ends (both optional) and the train.
nonisolated struct Station3DRequest: Hashable, Sendable {
    var stationID: String
    var from: Station3DPoint?
    var to: Station3DPoint?
    var train: Station3DTrain?

    init(stationID: String, from: Station3DPoint? = nil, to: Station3DPoint? = nil, train: Station3DTrain? = nil) {
        self.stationID = stationID; self.from = from; self.to = to; self.train = train
    }
}

nonisolated extension Station3DTrain {
    /// The walk's ends with the platform end at the train aimed at `door`: `to` where you board, `from` where you get
    /// off. Nil when that end is not a platform (the walk does not lead to the train).
    static func aimedEnds(from: Station3DPoint, to: Station3DPoint, role: Station3DTrain.Role, door: TrainLayout.Door?,
                                      model: Station3D.Model) -> (StationRouter.Endpoint, StationRouter.Endpoint)? {
        let platformEnd = role == .board ? to : from
        guard case .platform(let uic, let ref, let sector) = platformEnd else { return nil }
        let aimed: StationRouter.Endpoint
        if let door {
            aimed = .stop(StationRouter.StopRef(uic: uic.flatMap(Station3DCatalog.uic(of:)) ?? uic, ref: ref, sector: door.sector, at: door.xy))
        } else {
            aimed = Station3DPoint.platform(uic: uic, ref: ref, sector: sector).endpoint(in: model)
        }
        return role == .board ? (from.endpoint(in: model), aimed) : (aimed, to.endpoint(in: model))
    }
}
