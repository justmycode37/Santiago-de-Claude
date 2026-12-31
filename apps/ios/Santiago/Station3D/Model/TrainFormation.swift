import Foundation

/// A coach (or locomotive) of a train as it stands at one stop: its place, the platform's sectors it is in, class and
/// the pictograms on it. From the Train Formation Service by way of the engine (`GetFormation`).
nonisolated struct TrainCoach: Hashable, Sendable, Identifiable, Codable {
    enum Kind: String, Sendable, Codable { case coach, loco, restaurant, sleeper, luggage, other }
    /// Which classes it has seats of.
    enum Classes: Int, Sendable, Codable { case first = 1, second = 2, both = 12 }

    /// The same vehicle at every stop: its European vehicle number, the coach's number, else "pos:<position>".
    var id: String
    /// Its place in the train (1 = the first in the formation's order; locomotives count).
    var pos: Int
    /// The number on the coach (seat reservations).
    var number: Int?
    /// The platform's sectors it stands in at this stop.
    var sectors: [String]
    var classes: Classes?
    var kind: Kind
    /// Metres.
    var length: Double
    var closed = false
    /// Its class limits are lifted today (a 1st class coach anyone may use).
    var declassed = false
    var wheelchair = false
    var bike = false
    var stroller = false
    var family = false
    var business = false
    var lowFloor = false
    /// Where this part of the train goes, when it is split on the way.
    var goesTo: String?
    /// It stops where you get off; nil: not known.
    var reaches: Bool?

    private enum CodingKeys: String, CodingKey {
        case id, pos, number, sectors, classes = "cls", kind, length = "len", closed, declassed
        case wheelchair, bike, stroller, family, business, lowFloor, goesTo, reaches
    }
}

nonisolated enum TrainFormation {
    static func evu(of operatorName: String?) -> String? {
        Rules.ask(.formation, ["evu": operatorName ?? ""])
    }

    static func sectorList(_ s: String?) -> [String] {
        Rules.ask(.formation, ["sectors": s ?? ""]) ?? []
    }

    struct AtStop: Decodable, Sendable {
        var coaches: [TrainCoach]
        var sectors: [String]
    }

    private struct Query: Encodable {
        var formation: StationWire.Formation
        var uic: String
        var toUic: String?
        var arriving: Bool
        var section: String?
    }

    static func atStop(_ formation: Kante_V1_Formation?, uic: String, toUic: String?,
                       arriving: Bool, section: String?) -> AtStop?
    {
        guard let formation else { return nil }
        let query = Query(formation: .init(formation), uic: uic, toUic: toUic,
                          arriving: arriving, section: section)
        return Rules.ask(.formation, ["at": query])
    }

    static func coaches(_ formation: Kante_V1_Formation?, at uic: String, toUic: String? = nil,
                        arriving: Bool = false) -> [TrainCoach]?
    {
        atStop(formation, uic: uic, toUic: toUic, arriving: arriving, section: nil)?.coaches
    }

    static func coachesFor(_ coaches: [TrainCoach], travelClass: Int,
                           wheelchair: Bool) -> (picks: [Int], missing: StationWire.Missing?)
    {
        struct Request: Encodable { var coaches: [TrainCoach]; var cls: Int; var wheelchair: Bool }
        struct Fit: Decodable { var picks: [Int]; var missing: StationWire.Missing? }
        let request = Request(coaches: coaches, cls: travelClass, wheelchair: wheelchair)
        let fit: Fit? = Rules.ask(.formation, ["picks": request])
        return (fit?.picks ?? [], fit?.missing)
    }

    static func sectionSectors(_ coaches: [TrainCoach]) -> [String] {
        Rules.ask(.formation, ["section": coaches]) ?? []
    }
}

/// A formation as the rules take it.
nonisolated extension StationWire.Formation {
    init(_ f: Kante_V1_Formation) {
        self.init(
            stops: f.stops.map { stop in
                .init(goals: stop.goals.map {
                    .init(
                        destination: $0.destination,
                        fromPosition: Int($0.fromPosition),
                        toPosition: Int($0.toPosition)
                    )
                }, uic: stop.uic)
            },
            vehicles: f.vehicles.map(StationWire.Vehicle.init)
        )
    }
}

nonisolated extension StationWire.Vehicle {
    init(_ v: Kante_V1_FormationVehicle) {
        self.init()
        position = v.position; number = v.number
        typeCode = v.typeCode; evn = v.evn; fromUic = v.fromUic; toUic = v.toUic
        shortKind = v.shortKind; status = v.status; lengthM = v.lengthM.isFinite ? Double(v.lengthM) : nil
        seatsFirst = v.seatsFirst; seatsSecond = v.seatsSecond
        restaurantPlaces = v.restaurantPlaces; beds = v.beds
        bikeHooks = v.bikeHooks; wheelchairSpaces = v.wheelchairSpaces
        bikePlatform = v.bikePlatform; lowFloor = v.lowFloor; closed = v.closed
        wheelchair = v.wheelchair; bike = v.bike; stroller = v.stroller
        family = v.family; business = v.business
        stops = v.stops.map { .init(sectors: $0.sectors, uic: $0.uic) }
    }
}
