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
    enum PickMissing: String, Sendable { case portion, travelClass = "class", wheelchair }

    static func evu(of operatorName: String?) -> String? {
        Rules.ask(.formation, ["evu": operatorName ?? ""])
    }

    static func sectorList(_ s: String?) -> [String] {
        Rules.ask(.formation, ["sectors": s ?? ""]) ?? []
    }

    private struct Engine: Encodable {
        struct Stop: Encodable { var uic: String; var goals: [Goal] }
        struct Goal: Encodable { var fromPosition, toPosition: UInt32; var destination: String }
        struct Call: Encodable { var uic, sectors: String }
        struct Vehicle: Encodable {
            var position, number: UInt32
            var typeCode, evn, fromUic, toUic, shortKind, status: String
            var lengthM: Float?
            var seatsFirst, seatsSecond, restaurantPlaces, beds, bikeHooks, wheelchairSpaces: UInt32
            var bikePlatform, lowFloor, closed, wheelchair, bike, stroller, family, business: Bool
            var stops: [Call]

            init(_ v: Kante_V1_FormationVehicle) {
                position = v.position; number = v.number
                typeCode = v.typeCode; evn = v.evn; fromUic = v.fromUic; toUic = v.toUic
                shortKind = v.shortKind; status = v.status; lengthM = v.lengthM.isFinite ? v.lengthM : nil
                seatsFirst = v.seatsFirst; seatsSecond = v.seatsSecond
                restaurantPlaces = v.restaurantPlaces; beds = v.beds
                bikeHooks = v.bikeHooks; wheelchairSpaces = v.wheelchairSpaces
                bikePlatform = v.bikePlatform; lowFloor = v.lowFloor; closed = v.closed
                wheelchair = v.wheelchair; bike = v.bike; stroller = v.stroller
                family = v.family; business = v.business
                stops = v.stops.map { Call(uic: $0.uic, sectors: $0.sectors) }
            }
        }
        var stops: [Stop]
        var vehicles: [Vehicle]

        init(_ f: Kante_V1_Formation) {
            stops = f.stops.map { stop in
                Stop(uic: stop.uic, goals: stop.goals.map {
                    Goal(fromPosition: $0.fromPosition, toPosition: $0.toPosition, destination: $0.destination)
                })
            }
            vehicles = f.vehicles.map(Vehicle.init)
        }
    }

    struct AtStop: Decodable, Sendable {
        var coaches: [TrainCoach]
        var sectors: [String]
    }

    private struct Query: Encodable {
        var formation: Engine
        var uic: String
        var toUic: String?
        var arriving: Bool
        var section: String?
    }

    static func atStop(_ formation: Kante_V1_Formation?, uic: String, toUic: String?,
                       arriving: Bool, section: String?) -> AtStop?
    {
        guard let formation else { return nil }
        let query = Query(formation: Engine(formation), uic: uic, toUic: toUic,
                          arriving: arriving, section: section)
        return Rules.ask(.formation, ["at": query])
    }

    static func coaches(_ formation: Kante_V1_Formation?, at uic: String, toUic: String? = nil,
                        arriving: Bool = false) -> [TrainCoach]?
    {
        atStop(formation, uic: uic, toUic: toUic, arriving: arriving, section: nil)?.coaches
    }

    struct Pick: Decodable, Sendable { var i: Int; var ia: Int; var id: String }
    struct Selection: Decodable {
        var picks: [Int]
        var matches: [Pick]
        var missing: String?
    }
    private struct Request: Encodable {
        var coaches: [TrainCoach]; var cls: Int; var wheelchair: Bool; var alight: [String]?
    }

    static func selection(_ coaches: [TrainCoach], travelClass: Int, wheelchair: Bool,
                          alight: [TrainCoach]? = nil) -> Selection?
    {
        let request = Request(coaches: coaches, cls: travelClass, wheelchair: wheelchair, alight: alight?.map(\.id))
        return Rules.ask(.formation, ["picks": request])
    }

    static func coachesFor(_ coaches: [TrainCoach], travelClass: Int,
                           wheelchair: Bool) -> (picks: [Int], missing: PickMissing?)
    {
        let fit = selection(coaches, travelClass: travelClass, wheelchair: wheelchair)
        return (fit?.picks ?? [], fit?.missing.flatMap(PickMissing.init(rawValue:)))
    }

    static func sectionSectors(_ coaches: [TrainCoach]) -> [String] {
        Rules.ask(.formation, ["section": coaches]) ?? []
    }
}
