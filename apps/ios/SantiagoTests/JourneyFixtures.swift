// LOGIC_TEST
import CoreLocation
import Foundation
@testable import Santiago

/// Made-up engine answers for the journey tests.
nonisolated enum Fx {
    /// 2026-12-08 12:00:00 Swiss time (11:00 UTC): a winter day, UTC+1.
    static let noon: UInt32 = 1_796_727_600

    static func at(_ minutes: Int, _ seconds: Int = 0) -> UInt32 {
        UInt32(Int(noon) + minutes * 60 + seconds)
    }

    static func call(
        _ seq: UInt32,
        _ station: String,
        id: String = "st:Parentch:1:sloid:7000",
        label: String = "",
        sectors: String? = nil,
        arr: UInt32? = nil,
        dep: UInt32? = nil,
        aimedArr: UInt32? = nil,
        aimedDep: UInt32? = nil,
        live: Bool = false,
        planned: String? = nil,
        precision: Kante_V1_QuayPrecision = .edge,
        pos: CLLocationCoordinate2D? = nil,
        quay: String? = nil
    ) -> Kante_V1_StopCall {
        var c = Kante_V1_StopCall()
        c.seq = seq
        c.quay.id = quay ?? "ch:1:sloid:\(id.split(separator: ":").last ?? ""):0:\(seq)"
        c.quay.stationID = id
        c.quay.stationName = station
        c.quay.label = label
        if let sectors { c.quay.sectors = sectors }
        c.quay.precision = label.isEmpty ? .station : precision
        c.quay.pos = Kante_V1_Coord(pos ?? CLLocationCoordinate2D(latitude: 46.95 + Double(seq) / 100, longitude: 7.44))
        if let arr { c.arr = arr }
        if let dep { c.dep = dep }
        if let aimedArr { c.aimedArr = aimedArr } else if let arr { c.aimedArr = arr }
        if let aimedDep { c.aimedDep = aimedDep } else if let dep { c.aimedDep = dep }
        c.live = live
        if let planned { c.plannedLabel = planned }
        return c
    }

    static func line(_ name: String, category: String, mode: Kante_V1_Mode,
                     operator op: String = "SBB") -> Kante_V1_Line
    {
        var l = Kante_V1_Line()
        l.name = name
        l.category = category
        l.mode = mode
        l.operator = op
        return l
    }

    static func ride(
        _ trip: String,
        line: Kante_V1_Line,
        headsign: String,
        from: Kante_V1_StopCall,
        to: Kante_V1_StopCall,
        via: [Kante_V1_StopCall] = [],
        stay: Bool = false,
        cancelled: Bool = false
    ) -> Kante_V1_Leg {
        var r = Kante_V1_RideLeg()
        r.line = line
        r.headsign = headsign
        r.tripID = trip
        r.serviceDate = "2026-12-08"
        r.from = from
        r.to = to
        r.intermediate = via
        r.stayOnBoard = stay
        r.cancelled = cancelled
        var leg = Kante_V1_Leg()
        leg.ride = r
        return leg
    }

    static func walk(_ kind: Kante_V1_WalkKind, dep: UInt32, arr: UInt32, metres: UInt32 = 100, geometry: String = "",
                     from: CLLocationCoordinate2D = .init(latitude: 46.95, longitude: 7.44),
                     to: CLLocationCoordinate2D = .init(
                         latitude: 46.951,
                         longitude: 7.441
                     ),
                     approximate: Bool = false) -> Kante_V1_Leg
    {
        var w = Kante_V1_Walk()
        w.kind = kind
        w.dep = dep
        w.arr = arr
        w.durationS = Int32(arr - dep)
        w.distanceM = metres
        w.geometry = geometry
        w.approximate = approximate
        w.from.pos = Kante_V1_Coord(from)
        w.to.pos = Kante_V1_Coord(to)
        var leg = Kante_V1_Leg()
        leg.walk = w
        return leg
    }

    /// A journey of these legs: it leaves when its first leg does and arrives when its last does.
    static func journey(_ id: String, _ legs: [Kante_V1_Leg],
                        alerts: [Kante_V1_JourneyAlert] = []) -> Kante_V1_Journey
    {
        func start(_ l: Kante_V1_Leg) -> UInt32 {
            l.rideLeg.map { $0.from.dep } ?? l.walkLeg!.dep
        }
        func end(_ l: Kante_V1_Leg) -> UInt32 {
            l.rideLeg.map { $0.to.arr } ?? l.walkLeg!.arr
        }
        var j = Kante_V1_Journey()
        j.id = id
        j.legs = legs
        j.dep = start(legs[0])
        j.arr = end(legs[legs.count - 1])
        j.durationS = Int32(Int(j.arr) - Int(j.dep))
        j.transfers = UInt32(max(0, legs.filter { $0.rideLeg != nil }.count - 1))
        j.alerts = alerts
        return SaidStandIn.said(j)
    }

    static func alert(
        _ kind: Kante_V1_AlertKind,
        _ severity: Kante_V1_AlertSeverity = .warning,
        leg: UInt32? = nil,
        text: String = "text"
    ) -> Kante_V1_JourneyAlert {
        var a = Kante_V1_JourneyAlert()
        a.kind = kind
        a.severity = severity
        if let leg { a.leg = leg }
        a.text = text
        return a
    }

    static let ic = line("IC8", category: "IC", mode: .rail)
    static let s3 = line("S3", category: "S", mode: .rail)
    static let tram9 = line("9", category: "T", mode: .tram, operator: "Städtische Verkehrsbetriebe Bern")

    /// Bern → Zürich in one ride: leaves `dep` minutes after noon, takes `mins`.
    static func direct(_ id: String, dep: Int, mins: Int = 56, late: Int = 0) -> Kante_V1_Journey {
        let a = call(1, "Bern", id: "st:Parentch:1:sloid:7000", label: "7", dep: at(dep + late), aimedDep: at(dep))
        let b = call(
            2,
            "Zürich HB",
            id: "st:Parentch:1:sloid:3000",
            label: "31",
            arr: at(dep + mins + late),
            aimedArr: at(dep + mins)
        )
        return journey(id, [
            walk(.access, dep: at(dep - 3), arr: at(dep - 1)),
            ride("trip-\(id)", line: ic, headsign: "Zürich HB", from: a, to: b),
        ])
    }

    /// The answer as the engine gives it to a request with `choose`: every journey by its departure, the quickest that runs first, or
    /// the wanted one. (Which ones it would leave out is its own rule: engine/rust/crates/answer/src/choose.rs.)
    static func chosen(_ answer: Kante_V1_PlanResponse, for r: Kante_V1_PlanRequest) -> Kante_V1_PlanResponse {
        if case .onboard = r.start { return answer }
        guard r.hasChoose, !answer.hasChoice else { return answer }
        func offer(_ j: Kante_V1_Journey) -> Kante_V1_Offer {
            .with { o in
                (o.id, o.rides, o.dep, o.arr, o.transfers) = (j.id, Journey(j).ridesKey, j.dep, j.arr, j.transfers)
                o.cancelled = j.legs.contains(where: \.ride.cancelled)
            }
        }
        func isWanted(_ o: Kante_V1_Offer) -> Bool {
            // (of a line a link has only a check, "~17")
            func key(_ rides: String) -> String {
                r.choose.wanted.rides.contains("~") ? rides.replacing(#/\|[^| ]*(?= |$)/#, with: "") : rides
            }
            return r.choose.hasWanted && key(o.rides) == key(r.choose.wanted.rides)
        }
        let new = answer.journeys.map(offer), rides = Set(new.map(\.rides))
        let offers = (r.choose.shown.offers.filter { !rides.contains($0.rides) } + new).sorted { $0.dep < $1.dep }
        // (as the engine does: "arrive by" is the one that leaves last)
        func cost(_ o: Kante_V1_Offer) -> Int {
            (r.arriveBy ? -Int(o.dep) : Int(o.arr)) + Int(o.transfers) * 180
        }
        let quickest = offers.min { a, b in a.cancelled == b.cancelled ? cost(a) < cost(b) : b.cancelled }
        var out = answer
        out.choice.offers = offers
        out.choice.ranked = true
        if let wanted = offers.first(where: isWanted) { out.choice.wanted = wanted.id }
        let walk = answer.hasWalkOnly ? answer.walkOnly.id : nil
        if let best = out.choice.hasWanted ? out.choice.wanted : quickest?.id ?? walk { out.choice.best = best }
        return out
    }
}
