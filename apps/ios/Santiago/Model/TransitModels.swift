import Foundation
import SwiftProtobuf

/// Lightweight WGS-84 coordinate independent of CoreLocation so pure logic compiles on macOS and Linux.
nonisolated struct GeoPoint: Codable, Hashable, Sendable {
    var lat: Double
    var lon: Double

    static let bern = GeoPoint(lat: 46.9488, lon: 7.4391)
    static let zurich = GeoPoint(lat: 47.3779, lon: 8.5402)
    static let switzerlandCenter = GeoPoint(lat: 46.8182, lon: 8.2275)

    init(lat: Double, lon: Double) {
        self.lat = lat
        self.lon = lon
    }

    init?(coord: Kante_V1_Coord) {
        guard coord.latE7 != 0 || coord.lonE7 != 0 else { return nil }
        self.lat = Double(coord.latE7) / 1e7
        self.lon = Double(coord.lonE7) / 1e7
    }

    var isValid: Bool {
        lat.isFinite && lon.isFinite && (-90.0 ... 90.0).contains(lat) && (-180.0 ... 180.0).contains(lon)
    }

    var kanteCoord: Kante_V1_Coord {
        var coord = Kante_V1_Coord()
        coord.latE7 = Self.toE7(lat)
        coord.lonE7 = Self.toE7(lon)
        return coord
    }

    /// Great-circle haversine distance in meters.
    func distanceMeters(to other: GeoPoint) -> Double {
        let earthRadius = 6_371_000.0
        let dLat = (other.lat - lat) * .pi / 180.0
        let dLon = (other.lon - lon) * .pi / 180.0
        let lat1 = lat * .pi / 180.0
        let lat2 = other.lat * .pi / 180.0
        let sinLat = sin(dLat / 2.0)
        let sinLon = sin(dLon / 2.0)
        let a = sinLat * sinLat + cos(lat1) * cos(lat2) * sinLon * sinLon
        let c = 2.0 * atan2(sqrt(a), sqrt(max(0.0, 1.0 - a)))
        return earthRadius * c
    }

    private static func toE7(_ degrees: Double) -> Int32 {
        let scaled = (degrees * 1e7).rounded()
        guard scaled.isFinite else { return 0 }
        return Int32(min(max(scaled, Double(Int32.min)), Double(Int32.max)))
    }
}

/// Geographic bounding box used for live-vehicle queries and map camera fitting.
nonisolated struct GeoBounds: Equatable, Sendable {
    var southWest: GeoPoint
    var northEast: GeoPoint

    static let switzerland = GeoBounds(
        southWest: GeoPoint(lat: 45.80, lon: 5.95),
        northEast: GeoPoint(lat: 47.82, lon: 10.50)
    )

    var center: GeoPoint {
        GeoPoint(
            lat: (southWest.lat + northEast.lat) / 2.0,
            lon: (southWest.lon + northEast.lon) / 2.0
        )
    }

    var latSpan: Double {
        max(0.002, northEast.lat - southWest.lat)
    }

    var lonSpan: Double {
        max(0.002, northEast.lon - southWest.lon)
    }

    var kanteBBox: Kante_V1_BBox {
        var box = Kante_V1_BBox()
        box.southWest = southWest.kanteCoord
        box.northEast = northEast.kanteCoord
        return box
    }

    static func enclosing(_ points: [GeoPoint], paddingFraction: Double = 0.18) -> GeoBounds? {
        let valid = points.filter(\.isValid)
        guard let first = valid.first else { return nil }
        var minLat = first.lat
        var maxLat = first.lat
        var minLon = first.lon
        var maxLon = first.lon
        for p in valid.dropFirst() {
            minLat = min(minLat, p.lat)
            maxLat = max(maxLat, p.lat)
            minLon = min(minLon, p.lon)
            maxLon = max(maxLon, p.lon)
        }
        let dLat = max(0.002, (maxLat - minLat) * paddingFraction)
        let dLon = max(0.002, (maxLon - minLon) * paddingFraction)
        return GeoBounds(
            southWest: GeoPoint(lat: max(-90, minLat - dLat), lon: max(-180, minLon - dLon)),
            northEast: GeoPoint(lat: min(90, maxLat + dLat), lon: min(180, maxLon + dLon))
        )
    }
}

/// Transit modes supported by Kante.
nonisolated enum TransitMode: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case rail
    case tram
    case bus
    case metro
    case boat
    case funicular
    case cableway
    case rack
    case lift
    case onDemand
    case other

    var id: String { rawValue }

    init(proto: Kante_V1_Mode) {
        switch proto {
        case .rail: self = .rail
        case .tram: self = .tram
        case .bus: self = .bus
        case .metro: self = .metro
        case .boat: self = .boat
        case .funicular: self = .funicular
        case .cableway: self = .cableway
        case .rack: self = .rack
        case .lift: self = .lift
        case .onDemand: self = .onDemand
        default: self = .other
        }
    }

    var protoMode: Kante_V1_Mode {
        switch self {
        case .rail: return .rail
        case .tram: return .tram
        case .bus: return .bus
        case .metro: return .metro
        case .boat: return .boat
        case .funicular: return .funicular
        case .cableway: return .cableway
        case .rack: return .rack
        case .lift: return .lift
        case .onDemand: return .onDemand
        case .other: return .other
        }
    }

    /// Primary selectable modes shown in the planner filter bar.
    static let filterCases: [TransitMode] = [.rail, .tram, .bus, .metro, .boat, .funicular, .cableway]

    /// English key guaranteed to exist in `shared/i18n/{de,fr,it}.json`.
    var i18nKey: String {
        switch self {
        case .rail, .rack: return "Train"
        case .tram: return "Tram"
        case .bus, .onDemand: return "Bus"
        case .metro: return "Metro"
        case .boat: return "Boat"
        case .funicular: return "Funicular"
        case .cableway: return "Cable car"
        case .lift: return "Lift"
        case .other: return "Walk"
        }
    }

    var symbolName: String {
        switch self {
        case .rail, .rack: return "train.side.front.car"
        case .tram: return "tram"
        case .bus, .onDemand: return "bus.fill"
        case .metro: return "tram.tunnel.fill"
        case .boat: return "ferry.fill"
        case .funicular, .cableway: return "cablecar.fill"
        case .lift: return "arrow.up.arrow.down.square.fill"
        case .other: return "figure.walk"
        }
    }

    /// Fallback brand color when no operator/line match is present in `line-colors.json`.
    var fallbackColorRGB: UInt32 {
        switch self {
        case .rail, .rack: return 0xC8102E
        case .tram: return 0x0072CE
        case .bus, .onDemand: return 0xD97706
        case .metro: return 0x7C3AED
        case .boat: return 0x0284C7
        case .funicular, .cableway: return 0x0F766E
        case .lift: return 0x475569
        case .other: return 0x64748B
        }
    }
}

/// Kind of place returned by Kante Search/Reverse or created by the user.
nonisolated enum AppPlaceKind: String, Codable, Hashable, Sendable {
    case station
    case address
    case poi
    case coordinate

    init(proto: Kante_V1_PlaceKind) {
        switch proto {
        case .station: self = .station
        case .address: self = .address
        case .poi: self = .poi
        default: self = .coordinate
        }
    }

    var symbolName: String {
        switch self {
        case .station: return "tram.fill"
        case .address: return "mappin.and.ellipse"
        case .poi: return "star.circle.fill"
        case .coordinate: return "location.circle.fill"
        }
    }
}

/// Unified place representation across search, planning, boards, bookmarks, and share links.
nonisolated struct AppPlace: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var kind: AppPlaceKind
    var name: String
    var detail: String?
    var point: GeoPoint
    var modes: [TransitMode]
    var distanceMeters: Int?

    init(
        id: String,
        kind: AppPlaceKind = .station,
        name: String,
        detail: String? = nil,
        point: GeoPoint,
        modes: [TransitMode] = [],
        distanceMeters: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.name = name
        self.detail = detail
        self.point = point
        self.modes = modes
        self.distanceMeters = distanceMeters
    }

    init(proto: Kante_V1_Place) {
        self.id = proto.id.isEmpty ? "coord:\(proto.pos.latE7),\(proto.pos.lonE7)" : proto.id
        self.kind = AppPlaceKind(proto: proto.kind)
        self.name = proto.name.isEmpty ? (proto.hasDetail ? proto.detail : proto.id) : proto.name
        self.detail = proto.hasDetail && !proto.detail.isEmpty ? proto.detail : nil
        self.point = GeoPoint(coord: proto.pos) ?? .switzerlandCenter
        self.modes = proto.modes.map(TransitMode.init(proto:))
        self.distanceMeters = proto.hasDistM ? Int(proto.distM) : nil
    }

    var isStation: Bool {
        kind == .station || id.hasPrefix("st:")
    }

    /// Raw UIC/station ID suitable for `DeparturesRequest.station` or share links.
    var stationID: String? {
        if id.hasPrefix("st:") {
            return id
        }
        return kind == .station && !id.isEmpty ? id : nil
    }

    /// Converts to a Kante `PlaceRef` for `Plan` or `PlanWalk`.
    func toPlaceRef(exact: Bool = false) -> Kante_V1_PlaceRef {
        var ref = Kante_V1_PlaceRef()
        if !id.isEmpty && !id.hasPrefix("coord:") {
            ref.id = id
        }
        ref.pos = point.kanteCoord
        if !name.isEmpty {
            ref.name = name
        }
        ref.exact = exact
        return ref
    }

    static func coordinate(_ point: GeoPoint, name: String? = nil) -> AppPlace {
        let label = name ?? String(format: "%.5f, %.5f", point.lat, point.lon)
        let latE7 = Int(round(point.lat * 1e7))
        let lonE7 = Int(round(point.lon * 1e7))
        return AppPlace(
            id: "coord:\(latE7),\(lonE7)",
            kind: .coordinate,
            name: label,
            point: point
        )
    }
}

/// Platform/quay metadata at a stop call or departure.
nonisolated enum QuayNounKind: String, Codable, Hashable, Sendable {
    case stop
    case edge
    case track
    case pier
    case bay

    init(proto: Kante_V1_QuayNoun) {
        switch proto {
        case .stop: self = .stop
        case .edge: self = .edge
        case .track: self = .track
        case .pier: self = .pier
        case .bay: self = .bay
        default: self = .track
        }
    }

    var i18nKey: String {
        switch self {
        case .track: return "Platform"
        case .pier: return "Pier"
        case .bay: return "Bay"
        case .stop, .edge: return "Stop"
        }
    }
}

nonisolated struct QuayInfo: Hashable, Sendable {
    var id: String
    var stationID: String
    var stationName: String
    var label: String
    var sectors: String?
    var noun: QuayNounKind
    var point: GeoPoint?
    var level: Float?
    var plannedLabel: String?

    init(
        id: String = "",
        stationID: String = "",
        stationName: String = "",
        label: String = "",
        sectors: String? = nil,
        noun: QuayNounKind = .track,
        point: GeoPoint? = nil,
        level: Float? = nil,
        plannedLabel: String? = nil
    ) {
        self.id = id
        self.stationID = stationID
        self.stationName = stationName
        self.label = label
        self.sectors = sectors
        self.noun = noun
        self.point = point
        self.level = level
        self.plannedLabel = plannedLabel
    }

    init(proto: Kante_V1_Quay, plannedLabel: String? = nil) {
        self.id = proto.id
        self.stationID = proto.stationID
        self.stationName = proto.stationName
        self.label = proto.label
        self.sectors = proto.hasSectors && !proto.sectors.isEmpty ? proto.sectors : nil
        self.noun = QuayNounKind(proto: proto.noun)
        self.point = proto.hasPos ? GeoPoint(coord: proto.pos) : nil
        self.level = proto.hasLevel ? proto.level : nil
        self.plannedLabel = plannedLabel
    }

    var isPlatformChanged: Bool {
        guard let plannedLabel, !plannedLabel.isEmpty, !label.isEmpty else { return false }
        return plannedLabel != label
    }
}

/// Realtime state of a ride or vehicle.
nonisolated enum LiveStatus: String, Hashable, Sendable {
    case unknown
    case observed
    case predicted
    case timetable
    case stale

    init(proto: Kante_V1_LiveState) {
        switch proto {
        case .observed: self = .observed
        case .predicted: self = .predicted
        case .timetable: self = .timetable
        case .stale: self = .stale
        default: self = .unknown
        }
    }

    var isLive: Bool {
        self == .observed || self == .predicted
    }
}

/// One stop along a ride leg or trip.
nonisolated struct StopCallItem: Hashable, Identifiable, Sendable {
    var seq: UInt32
    var quay: QuayInfo
    var arrival: UInt32?
    var departure: UInt32?
    var aimedArrival: UInt32?
    var aimedDeparture: UInt32?
    var skipped: Bool
    var onRequest: Bool
    var isLive: Bool

    var id: String { "\(seq)-\(quay.id)-\(quay.stationID)" }

    init(
        seq: UInt32,
        quay: QuayInfo,
        arrival: UInt32? = nil,
        departure: UInt32? = nil,
        aimedArrival: UInt32? = nil,
        aimedDeparture: UInt32? = nil,
        skipped: Bool = false,
        onRequest: Bool = false,
        isLive: Bool = false
    ) {
        self.seq = seq
        self.quay = quay
        self.arrival = arrival
        self.departure = departure
        self.aimedArrival = aimedArrival
        self.aimedDeparture = aimedDeparture
        self.skipped = skipped
        self.onRequest = onRequest
        self.isLive = isLive
    }

    init(proto: Kante_V1_StopCall) {
        self.seq = proto.seq
        let planned = proto.hasPlannedLabel && !proto.plannedLabel.isEmpty ? proto.plannedLabel : nil
        self.quay = QuayInfo(proto: proto.quay, plannedLabel: planned)
        self.arrival = proto.hasArr ? proto.arr : nil
        self.departure = proto.hasDep ? proto.dep : nil
        self.aimedArrival = proto.hasAimedArr ? proto.aimedArr : nil
        self.aimedDeparture = proto.hasAimedDep ? proto.aimedDep : nil
        self.skipped = proto.skipped
        self.onRequest = proto.onRequest
        self.isLive = proto.live
    }

    var departureDelaySeconds: Int? {
        guard let dep = departure, let aimed = aimedDeparture else { return nil }
        return Int(dep) - Int(aimed)
    }

    var arrivalDelaySeconds: Int? {
        guard let arr = arrival, let aimed = aimedArrival else { return nil }
        return Int(arr) - Int(aimed)
    }
}

/// One turn/instruction inside a walking leg.
nonisolated struct WalkStepSummary: Hashable, Identifiable, Sendable {
    var index: Int
    var kind: Kante_V1_WalkStepKind
    var text: String
    var distanceMeters: Int
    var durationSeconds: Int
    var name: String?

    var id: Int { index }

    init(index: Int, proto: Kante_V1_WalkStep) {
        self.index = index
        self.kind = proto.kind
        self.text = proto.text
        self.distanceMeters = Int(proto.distM)
        self.durationSeconds = Int(proto.durS)
        self.name = proto.hasName && !proto.name.isEmpty ? proto.name : nil
    }

    var symbolName: String {
        switch kind {
        case .stairsUp: return "figure.stairs"
        case .stairsDown: return "figure.stairs"
        case .escalatorUp, .escalatorDown: return "stairs"
        case .lift: return "arrow.up.arrow.down.square"
        case .rampUp, .rampDown: return "figure.roll"
        case .enter, .exit: return "door.left.hand.open"
        case .platform: return "tram.fill"
        case .arrive: return "mappin.and.ellipse"
        default: return "figure.walk"
        }
    }
}

/// Walking segment inside a planned journey or standalone walk.
nonisolated struct WalkLegSummary: Hashable, Identifiable, Sendable {
    var id: String
    var kind: Kante_V1_WalkKind
    var fromName: String
    var toName: String
    var fromPoint: GeoPoint?
    var toPoint: GeoPoint?
    var dep: UInt32
    var arr: UInt32
    var durationSeconds: Int
    var distanceMeters: Int
    var climbMeters: Int
    var descentMeters: Int
    var stairsUp: Int
    var stairsDown: Int
    var lifts: Int
    var escalators: Int
    var stepFree: Bool
    var approximate: Bool
    var hasDoor: Bool
    var path: [GeoPoint]
    var steps: [WalkStepSummary]

    init(index: Int, proto: Kante_V1_Walk) {
        self.id = "walk-\(index)-\(proto.dep)-\(proto.distanceM)"
        self.kind = proto.kind
        self.fromName = proto.from.name
        self.toName = proto.to.name
        self.fromPoint = proto.from.hasPos ? GeoPoint(coord: proto.from.pos) : nil
        self.toPoint = proto.to.hasPos ? GeoPoint(coord: proto.to.pos) : nil
        self.dep = proto.dep
        self.arr = proto.arr
        self.durationSeconds = Int(proto.durationS)
        self.distanceMeters = Int(proto.distanceM)
        self.climbMeters = Int(proto.climbM)
        self.descentMeters = Int(proto.descentM)
        self.stairsUp = Int(proto.stairsUp)
        self.stairsDown = Int(proto.stairsDown)
        self.lifts = Int(proto.lifts)
        self.escalators = Int(proto.escalators)
        self.stepFree = proto.stepFree
        self.approximate = proto.approximate
        self.hasDoor = proto.hasDoor
        let decoded = PolylineCodec.decode(proto.geometry, precision: PolylineCodec.standardPrecision)
        if !decoded.isEmpty {
            self.path = decoded
        } else {
            self.path = [fromPoint, toPoint].compactMap { $0 }
        }
        self.steps = proto.steps.enumerated().map { WalkStepSummary(index: $0.offset, proto: $0.element) }
    }
}

/// Public transport ride segment inside a planned journey.
nonisolated struct RideLegSummary: Hashable, Identifiable, Sendable {
    var id: String
    var lineName: String
    var category: String
    var mode: TransitMode
    var operatorName: String
    var headsign: String
    var number: String?
    var tripID: String
    var serviceDate: String
    var from: StopCallItem
    var to: StopCallItem
    var plannedDep: UInt32?
    var plannedArr: UInt32?
    var lastRefreshedAt: UInt32?
    var intermediate: [StopCallItem]
    var path: [GeoPoint]
    var stayOnBoard: Bool
    var onboard: Bool
    var cancelled: Bool
    var liveStatus: LiveStatus
    var headwaySeconds: Int?
    var color: LineColorPair

    init(index: Int, proto: Kante_V1_RideLeg, colors: LineColors) {
        self.id = "ride-\(index)-\(proto.tripID)-\(proto.from.seq)"
        self.lineName = proto.line.name.isEmpty ? proto.line.category : proto.line.name
        self.category = proto.line.category
        self.mode = TransitMode(proto: proto.line.mode)
        self.operatorName = proto.line.operator
        self.headsign = proto.headsign
        self.number = proto.hasNumber && !proto.number.isEmpty ? proto.number : nil
        self.tripID = proto.tripID
        self.serviceDate = proto.serviceDate
        self.from = StopCallItem(proto: proto.from)
        self.to = StopCallItem(proto: proto.to)
        self.plannedDep = proto.from.hasDep ? proto.from.dep : (proto.from.hasAimedDep ? proto.from.aimedDep : nil)
        self.plannedArr = proto.to.hasArr ? proto.to.arr : (proto.to.hasAimedArr ? proto.to.aimedArr : nil)
        self.intermediate = proto.intermediate.map(StopCallItem.init(proto:))
        let encoded = !proto.path.isEmpty ? proto.path : proto.geometry
        let decoded = PolylineCodec.decode(encoded, precision: PolylineCodec.standardPrecision)
        if !decoded.isEmpty {
            self.path = decoded
        } else {
            self.path = ([from] + intermediate + [to]).compactMap(\.quay.point)
        }
        self.stayOnBoard = proto.stayOnBoard
        self.onboard = proto.onboard
        self.cancelled = proto.cancelled
        self.liveStatus = LiveStatus(proto: proto.live)
        self.headwaySeconds = proto.hasHeadwayS ? Int(proto.headwayS) : nil
        self.color = colors.resolve(
            operatorName: proto.line.operator,
            lineName: self.lineName,
            headsign: proto.headsign,
            mode: self.mode
        )
    }

    var allStops: [StopCallItem] {
        [from] + intermediate + [to]
    }

    var stopCount: Int {
        intermediate.count + 1
    }

    var departureTime: UInt32 {
        from.departure ?? from.aimedDeparture ?? 0
    }

    var arrivalTime: UInt32 {
        to.arrival ?? to.aimedArrival ?? 0
    }

    /// Compact wanted-ride token `"LINE|st:FROM_STATION|DEP|st:TO_STATION"` used in cross-platform share links.
    var shareRideToken: String {
        let line = lineName.replacingOccurrences(of: " ", with: "")
        let fromStation = from.quay.stationID.hasPrefix("st:") ? from.quay.stationID : "st:\(from.quay.stationID)"
        let toStation = to.quay.stationID.hasPrefix("st:") ? to.quay.stationID : "st:\(to.quay.stationID)"
        let dep = from.aimedDeparture ?? from.departure ?? 0
        return "\(line)|\(fromStation)|\(dep)|\(toStation)"
    }
}

/// Either a transit ride or a walk leg.
nonisolated enum LegSummary: Hashable, Identifiable, Sendable {
    case ride(RideLegSummary)
    case walk(WalkLegSummary)

    var id: String {
        switch self {
        case .ride(let ride): return ride.id
        case .walk(let walk): return walk.id
        }
    }

    var path: [GeoPoint] {
        switch self {
        case .ride(let ride): return ride.path
        case .walk(let walk): return walk.path
        }
    }
}

/// Disruption or advisory alert attached to a journey.
nonisolated struct JourneyAlertItem: Hashable, Identifiable, Sendable {
    var index: Int
    var severity: Kante_V1_AlertSeverity
    var kind: Kante_V1_AlertKind
    var legIndex: Int?
    var text: String

    var id: Int { index }

    init(index: Int, proto: Kante_V1_JourneyAlert) {
        self.index = index
        self.severity = proto.severity
        self.kind = proto.kind
        self.legIndex = proto.hasLeg ? Int(proto.leg) : nil
        self.text = proto.text
    }
}

/// Full planned journey ready for UI display, map drawing, live refresh, saving, and sharing.
nonisolated struct JourneySummary: Hashable, Identifiable, Sendable {
    var id: String
    var dep: UInt32
    var arr: UInt32
    var durationSeconds: Int
    var transfers: Int
    var walkSeconds: Int
    var walkMeters: Int
    var legs: [LegSummary]
    var alerts: [JourneyAlertItem]
    var fromPlace: AppPlace?
    var toPlace: AppPlace?
    var said: Kante_V1_JourneySaid?

    init(
        proto: Kante_V1_Journey,
        from: AppPlace? = nil,
        to: AppPlace? = nil,
        colors: LineColors = .empty
    ) {
        self.id = proto.id.isEmpty ? "j-\(proto.dep)-\(proto.arr)-\(proto.transfers)" : proto.id
        self.dep = proto.dep
        self.arr = proto.arr
        self.durationSeconds = Int(proto.durationS)
        self.transfers = Int(proto.transfers)
        self.walkSeconds = Int(proto.walkS)
        self.walkMeters = Int(proto.walkM)
        self.legs = proto.legs.enumerated().compactMap { index, leg in
            switch leg.kind {
            case .ride(let ride):
                return .ride(RideLegSummary(index: index, proto: ride, colors: colors))
            case .walk(let walk):
                return .walk(WalkLegSummary(index: index, proto: walk))
            case nil:
                return nil
            }
        }
        self.alerts = proto.alerts.enumerated().map { JourneyAlertItem(index: $0.offset, proto: $0.element) }
        self.fromPlace = from
        self.toPlace = to
        self.said = proto.hasSaid ? proto.said : nil
    }

    var rideLegs: [RideLegSummary] {
        legs.compactMap {
            if case .ride(let ride) = $0 { return ride }
            return nil
        }
    }

    var isCancelled: Bool {
        rideLegs.contains(where: \.cancelled)
    }

    var firstDelayMinutes: Int? {
        if let said, said.hasLateMin {
            return Int(said.lateMin)
        }
        guard let first = rideLegs.first, let delay = first.from.departureDelaySeconds else {
            return nil
        }
        let mins = Int((Double(delay) / 60.0).rounded())
        return mins == 0 ? nil : mins
    }

    var allPoints: [GeoPoint] {
        var pts: [GeoPoint] = []
        for leg in legs {
            pts.append(contentsOf: leg.path)
        }
        if pts.isEmpty {
            if let fromPlace { pts.append(fromPlace.point) }
            if let toPlace { pts.append(toPlace.point) }
        }
        return pts
    }

    var shareRideTokens: [String] {
        rideLegs.map(\.shareRideToken)
    }

    /// Builds a `HeldJourney` proto for live `Refresh` requests.
    func toHeldJourney() -> Kante_V1_HeldJourney {
        var held = Kante_V1_HeldJourney()
        held.legs = legs.map { leg in
            var heldLeg = Kante_V1_HeldLeg()
            switch leg {
            case .ride(let ride):
                var heldRide = Kante_V1_HeldRide()
                heldRide.tripID = ride.tripID
                heldRide.serviceDate = ride.serviceDate
                heldRide.fromSeq = ride.from.seq
                heldRide.toSeq = ride.to.seq
                if let dep = ride.plannedDep ?? ride.from.departure { heldRide.dep = dep }
                if let arr = ride.plannedArr ?? ride.to.arrival { heldRide.arr = arr }
                if let lastAt = ride.lastRefreshedAt {
                    if let lastDep = ride.from.departure { heldRide.lastDep = lastDep }
                    if let lastArr = ride.to.arrival { heldRide.lastArr = lastArr }
                    heldRide.lastAt = lastAt
                }
                heldRide.stayOnBoard = ride.stayOnBoard
                heldRide.onboard = ride.onboard
                heldRide.cancelled = ride.cancelled
                heldLeg.ride = heldRide
            case .walk(let walk):
                var heldWalk = Kante_V1_HeldWalk()
                heldWalk.kind = walk.kind
                heldWalk.dep = walk.dep
                heldWalk.durationS = Int32(walk.durationSeconds)
                heldWalk.distanceM = UInt32(max(0, walk.distanceMeters))
                heldWalk.door = walk.hasDoor
                heldLeg.walk = heldWalk
            }
            return heldLeg
        }
        if let said {
            held.said = said
        }
        return held
    }

    /// Applies updated live trips & `JourneySaid` from a `RefreshResponse`.
    func applying(
        refreshTrips: [Kante_V1_Trip],
        newSaid: Kante_V1_JourneySaid?,
        refreshedAt: UInt32? = nil
    ) -> JourneySummary {
        var copy = self
        let tripMap = Dictionary(
            refreshTrips.map { ("\($0.tripID)|\($0.serviceDate)", $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        copy.legs = legs.map { leg in
            guard case .ride(var ride) = leg,
                  let updated = tripMap["\(ride.tripID)|\(ride.serviceDate)"]
            else {
                return leg
            }
            ride.cancelled = updated.cancelled
            ride.liveStatus = LiveStatus(proto: updated.live)
            let callsBySeq = Dictionary(
                updated.calls.map { ($0.seq, StopCallItem(proto: $0)) },
                uniquingKeysWith: { _, latest in latest }
            )
            if let updatedFrom = callsBySeq[ride.from.seq] {
                ride.from = updatedFrom
            }
            if let updatedTo = callsBySeq[ride.to.seq] {
                ride.to = updatedTo
            }
            ride.intermediate = ride.intermediate.map { callsBySeq[$0.seq] ?? $0 }
            if let refreshedAt {
                ride.lastRefreshedAt = refreshedAt
            }
            return .ride(ride)
        }
        if let newSaid, newSaid.leave > 0 {
            copy.said = newSaid
            copy.dep = newSaid.leave
            if newSaid.arrive > 0 {
                copy.arr = newSaid.arrive
                copy.durationSeconds = max(0, Int(newSaid.arrive) - Int(newSaid.leave))
            }
        }
        return copy
    }
}

/// Departure row displayed on a station departure board.
nonisolated struct DepartureItem: Hashable, Identifiable, Sendable {
    var id: String
    var tripID: String
    var serviceDate: String
    var seq: UInt32
    var lineName: String
    var category: String
    var mode: TransitMode
    var operatorName: String
    var headsign: String
    var number: String?
    var dep: UInt32
    var aimedDep: UInt32?
    var isLive: Bool
    var cancelled: Bool
    var quay: QuayInfo
    var towards: String?
    var color: LineColorPair

    init(proto: Kante_V1_Departure, quays: [String: QuayInfo], colors: LineColors) {
        self.id = "\(proto.tripID)-\(proto.serviceDate)-\(proto.seq)-\(proto.dep)"
        self.tripID = proto.tripID
        self.serviceDate = proto.serviceDate
        self.seq = proto.seq
        self.lineName = proto.line.name.isEmpty ? proto.line.category : proto.line.name
        self.category = proto.line.category
        self.mode = TransitMode(proto: proto.line.mode)
        self.operatorName = proto.line.operator
        self.headsign = proto.headsign
        self.number = proto.hasNumber && !proto.number.isEmpty ? proto.number : nil
        self.dep = proto.dep
        self.aimedDep = proto.hasAimedDep ? proto.aimedDep : nil
        self.isLive = proto.live
        self.cancelled = proto.cancelled
        var resolvedQuay = quays[proto.quayID] ?? QuayInfo(id: proto.quayID)
        if proto.hasPlannedLabel && !proto.plannedLabel.isEmpty {
            resolvedQuay.plannedLabel = proto.plannedLabel
        }
        self.quay = resolvedQuay
        self.towards = proto.hasTowards && !proto.towards.isEmpty ? proto.towards : nil
        self.color = colors.resolve(
            operatorName: proto.line.operator,
            lineName: self.lineName,
            headsign: proto.headsign,
            mode: self.mode
        )
    }

    var delaySeconds: Int? {
        guard let aimedDep else { return nil }
        return Int(dep) - Int(aimedDep)
    }

    var delayMinutes: Int? {
        guard let delaySeconds else { return nil }
        let minutes = Int((Double(delaySeconds) / 60.0).rounded())
        return minutes == 0 ? nil : minutes
    }
}

/// Full stop list and trajectory for a single transit trip (`GetTrip`).
nonisolated struct TripDetail: Hashable, Identifiable, Sendable {
    var id: String { "\(tripID)|\(serviceDate)" }
    var tripID: String
    var serviceDate: String
    var lineName: String
    var category: String
    var mode: TransitMode
    var operatorName: String
    var headsign: String
    var number: String?
    var calls: [StopCallItem]
    var path: [GeoPoint]
    var liveStatus: LiveStatus
    var cancelled: Bool
    var extra: Bool
    var positionPoint: GeoPoint?
    var color: LineColorPair

    init(proto: Kante_V1_Trip, colors: LineColors = .empty) {
        self.tripID = proto.tripID
        self.serviceDate = proto.serviceDate
        self.lineName = proto.line.name.isEmpty ? proto.line.category : proto.line.name
        self.category = proto.line.category
        self.mode = TransitMode(proto: proto.line.mode)
        self.operatorName = proto.line.operator
        self.headsign = proto.headsign
        self.number = proto.hasNumber && !proto.number.isEmpty ? proto.number : nil
        self.calls = proto.calls.map(StopCallItem.init(proto:))
        let encoded = !proto.path.isEmpty ? proto.path : proto.geometry
        let decoded = PolylineCodec.decode(encoded, precision: PolylineCodec.standardPrecision)
        self.path = decoded.isEmpty ? calls.compactMap(\.quay.point) : decoded
        self.liveStatus = LiveStatus(proto: proto.live)
        self.cancelled = proto.cancelled
        self.extra = proto.extra
        self.positionPoint = proto.hasPosition && proto.position.hasPoint
            ? GeoPoint(coord: proto.position.point)
            : nil
        self.color = colors.resolve(
            operatorName: proto.line.operator,
            lineName: self.lineName,
            headsign: proto.headsign,
            mode: self.mode
        )
    }
}

/// Live vehicle position shown on the map.
nonisolated struct LiveVehicle: Hashable, Identifiable, Sendable {
    var id: String { "\(tripID)|\(serviceDate)" }
    var tripID: String
    var serviceDate: String
    var lineName: String
    var mode: TransitMode
    var operatorName: String
    var headsign: String
    var point: GeoPoint
    var heading: Double?
    var nextStop: String
    var liveStatus: LiveStatus
    var color: LineColorPair

    init?(proto: Kante_V1_Vehicle, colors: LineColors = .empty) {
        let point = (proto.hasPoint ? GeoPoint(coord: proto.point) : nil)
            ?? (proto.hasFrom ? GeoPoint(coord: proto.from) : nil)
        guard let point, point.isValid else { return nil }
        self.tripID = proto.tripID
        self.serviceDate = proto.serviceDate
        self.lineName = proto.line.name.isEmpty ? proto.line.category : proto.line.name
        self.mode = TransitMode(proto: proto.line.mode)
        self.operatorName = proto.line.operator
        self.headsign = proto.headsign
        self.point = point
        self.heading = proto.hasHeading ? Double(proto.heading) : nil
        self.nextStop = proto.nextStop
        self.liveStatus = LiveStatus(proto: proto.live)
        self.color = colors.resolve(
            operatorName: proto.line.operator,
            lineName: self.lineName,
            headsign: proto.headsign,
            mode: self.mode
        )
    }
}

/// User-facing walk speed presets mapped to meters/second for Kante `PlanOptions`.
nonisolated enum WalkSpeedPreset: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case slow
    case normal
    case fast

    var id: String { rawValue }

    var metersPerSecond: Float {
        switch self {
        case .slow: return 0.9
        case .normal: return 1.25
        case .fast: return 1.6
        }
    }

    var i18nKey: String {
        switch self {
        case .slow: return "Slow"
        case .normal: return "Normal"
        case .fast: return "Fast"
        }
    }
}

/// Appearance preference for the SwiftUI app.
nonisolated enum AppTheme: String, Codable, CaseIterable, Hashable, Sendable, Identifiable {
    case system
    case light
    case dark

    var id: String { rawValue }
}

/// Planning filter options bound to the planner screen.
nonisolated struct PlanFilter: Equatable, Sendable {
    var useCurrentTime: Bool = true
    var time: Date = Date()
    var arriveBy: Bool = false
    var viaPlaces: [AppPlace] = []
    var allowedModes: Set<TransitMode> = Set(TransitMode.filterCases)
    var stepFree: Bool = false
    var avoidStairs: Bool = false
    var walkSpeed: WalkSpeedPreset = .normal
    var lessOutside: Bool = false
    var wantedRides: [String] = []

    var effectiveTimestamp: UInt32? {
        useCurrentTime ? nil : SwissTime.kanteSeconds(from: time)
    }

    func toPlanOptions() -> Kante_V1_PlanOptions {
        var options = Kante_V1_PlanOptions()
        options.walkSpeed = walkSpeed.metersPerSecond
        if stepFree {
            options.wheelchair = true
            options.stairs = .never
            options.escalators = false
        } else if avoidStairs {
            options.stairs = .avoid
        } else {
            options.stairs = .ok
        }
        if !allowedModes.isEmpty && allowedModes.count < TransitMode.filterCases.count {
            options.modes = allowedModes.map(\.protoMode)
        }
        return options
    }
}

/// Persisted user preferences.
nonisolated struct UserSettings: Codable, Equatable, Sendable {
    var theme: AppTheme = .system
    var language: AppLanguage = .system
    var walkSpeed: WalkSpeedPreset = .normal
    var stepFree: Bool = false
    var avoidStairs: Bool = false
    var showLiveVehicles: Bool = true
}

/// Persisted bookmark of a journey for quick re-opening or sharing.
nonisolated struct SavedJourney: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var from: AppPlace
    var to: AppPlace
    var via: [AppPlace]
    var dep: UInt32
    var arr: UInt32
    var lineSummary: [String]
    var wantedRides: [String]
    var savedAt: Date

    init(journey: JourneySummary, from: AppPlace, to: AppPlace, via: [AppPlace] = [], savedAt: Date = Date()) {
        self.id = "\(from.id)|\(to.id)|\(journey.dep)|\(journey.shareRideTokens.joined(separator: ","))"
        self.from = from
        self.to = to
        self.via = via
        self.dep = journey.dep
        self.arr = journey.arr
        self.lineSummary = journey.rideLegs.map(\.lineName)
        self.wantedRides = journey.shareRideTokens
        self.savedAt = savedAt
    }
}

/// Summary of `GetMeta` shown in Settings.
nonisolated struct ServerMetaSummary: Equatable, Sendable {
    var feedVersion: String
    var validFrom: String
    var validTo: String
    var realtimeEnabled: Bool
    var realtimeTrips: Int
    var stationCount: Int
    var commit: String?
    var attribution: [String]

    init(proto: Kante_V1_Meta) {
        self.feedVersion = proto.feedVersion
        self.validFrom = proto.validFrom
        self.validTo = proto.validTo
        self.realtimeEnabled = proto.hasRealtime && proto.realtime.enabled
        self.realtimeTrips = proto.hasRealtime && proto.realtime.hasTrips ? Int(proto.realtime.trips) : 0
        self.stationCount = proto.hasCounts ? Int(proto.counts.stations) : 0
        self.commit = proto.hasCommit && !proto.commit.isEmpty ? proto.commit : nil
        self.attribution = proto.attribution
    }
}
