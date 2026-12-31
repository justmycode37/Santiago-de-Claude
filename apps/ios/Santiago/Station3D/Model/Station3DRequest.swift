import CoreLocation
import Foundation

/// One end of a walk through a station, as the journey screens know it: a platform, a way in, or a position. What the
/// station's model does not know of a platform falls back to the position (station3d.ts `Station3DEndpoint`).
nonisolated struct Station3DPoint: Hashable, Sendable {
    /// The stop's number (or the engine's station id) and the platform: "7", "7A-D", "Kante H".
    var uic: String?
    var ref: String?
    var sector: String?
    /// A way in or out, by name ("Bahnhofplatz").
    var entrance: String?
    var latitude: Double?
    var longitude: Double?
    var level: Double?
    /// The number of its floor, as the timetable has it: which of the model's that is, the rules know.
    var number: Double?
    /// A bay without a name: the stop's nearest to the position, no further from it than so many metres.
    var tolerance: Double?
    /// The position is where the train or bus stands at the platform: the way starts or ends right there, not anywhere along the platform.
    var isSpot = false
    /// What the end is called where it is a position: "the start", "the way in".
    var label: String?

    /// A platform or stop edge; `at`: where it is, for a station whose model does not have it.
    static func platform(
        uic: String?,
        ref: String,
        sector: String? = nil,
        at c: CLLocationCoordinate2D? = nil,
        level: Double? = nil
    ) -> Station3DPoint {
        Station3DPoint(uic: uic, ref: ref, sector: sector, latitude: c?.latitude, longitude: c?.longitude, level: level)
    }
    static func entrance(_ name: String) -> Station3DPoint {
        Station3DPoint(entrance: name)
    }
    static func coordinate(latitude: Double, longitude: Double, level: Double? = nil,
                           label: String? = nil) -> Station3DPoint
    {
        Station3DPoint(latitude: latitude, longitude: longitude, level: level, label: label)
    }

    var coordinate: CLLocationCoordinate2D? {
        guard let latitude, let longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// The platform as a whole, wherever along it one stands.
    var anywhere: Station3DPoint { var p = self; p.isSpot = false; return p }

    /// The same point: the same text.
    var id: String {
        [
            uic,
            ref,
            sector,
            entrance,
            latitude.map { "\($0)" },
            longitude.map { "\($0)" },
            level.map { "\($0)" },
            number.map { "#\($0)" },
            tolerance.map { "~\($0)" },
            isSpot ? "spot" : nil
        ].map { $0 ?? "" }.joined(separator: ",")
    }

    func endpoint(in model: Station3D.Model) -> StationRouter.Endpoint {
        let xy = coordinate.map(model.toLocal)
        let uic = uic.flatMap(Station3DCatalog.uic(of:)) ?? uic
        if let ref { return .stop(
            .init(uic: uic, ref: ref, sector: sector, at: isSpot ? xy : nil),
            fallback: xy,
            level: level,
            number: number
        ) }
        if let tolerance, let uic, let xy { return .bay(xy, uic: uic, tolerance: tolerance, number: number) }
        if let entrance { return .entrance(entrance) }
        return .position(xy ?? .zero, level: level)
    }
}

/// What the journey screens hand the 3D station view: the station, the walk's two ends (both optional) and the trains.
nonisolated struct Station3DRequest: Hashable, Sendable, Identifiable {
    /// The engine's station id, a UIC number, a model's key or a name.
    var stationID: String
    var title: String?
    var from: Station3DPoint?
    var to: Station3DPoint?
    /// The train the walk leads to, and the one it comes from. Their ends say where on the platform to board.
    var board: StationTrain?
    var alight: StationTrain?
    /// The journey's own walk, shown where the station has a layout but no walking graph.
    var walk: StationJourneyWalk?
    /// The walk from here to `to` is asked of the engine (a layout's platform near you).
    var walkFrom: Station3DPoint?
    /// Without a walk: the traveller finds their way themselves ("Find your way").
    var explore: Bool
    /// "YYYY-MM-DD", the day closures count for; nil: today.
    var day: String?
    /// The step of the journey it was opened from: "Done" goes on to the next one.
    var step: Int?
    var id: Int { hashValue }

    init(
        stationID: String,
        title: String? = nil,
        from: Station3DPoint? = nil,
        to: Station3DPoint? = nil,
        board: StationTrain? = nil,
        alight: StationTrain? = nil,
        walk: StationJourneyWalk? = nil,
        walkFrom: Station3DPoint? = nil,
        explore: Bool = false,
        day: String? = nil,
        step: Int? = nil
    ) {
        self.stationID = stationID; self.title = title; self.from = from; self.to = to; self.board = board; self
            .alight = alight
        self.walk = walk; self.walkFrom = walkFrom; self.explore = explore; self.day = day; self.step = step
    }

    /// Where the walk comes to the platform it leads to, however far along that the train stands: the door nearest to it is looked for from there.
    func platformEnd(in model: Station3D.Model, prefs: StationRouter.Prefs) -> Station3D.XY? {
        guard let from, let to else { return nil }
        return StationRouter.route(
            model,
            from: from.endpoint(in: model),
            to: to.anywhere.endpoint(in: model),
            prefs: prefs,
            isDrawn: false
        )?.points.last?.xy
    }
}

/// The same, worked out once for each way of walking: also where there is no way, and for all who ask meanwhile.
nonisolated struct PlatformEnds: Sendable {
    private let found = AnswerCache<Station3D.XY?>(limit: 4)

    func end(_ prefs: StationRouter.Prefs, look: @escaping @Sendable () async -> Station3D.XY?) async -> Station3D.XY? {
        await found.value("\(prefs.hashValue)", keep: { _ in .infinity }, make: look)
    }
}
