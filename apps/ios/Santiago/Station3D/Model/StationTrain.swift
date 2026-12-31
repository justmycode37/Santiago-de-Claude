import CoreLocation
import Foundation

/// A train, tram or bus of a journey as the station view and the coach choice know it: both ends of the ride, its
/// number and day, and the trains before and after it that the coach is chosen together with (train-formation.ts
/// `Station3DTrain`).
nonisolated struct StationTrain: Hashable, Sendable, Identifiable {
    enum Mode: String, Hashable, Sendable { case train, tram, bus, other }
    enum Role: String, Hashable, Sendable, Codable { case board, alight }

    /// One end of a ride: the stop, its platform, the station model it is in and the other end of the walk there (at
    /// the boarding end where the walk starts, at the alighting end where it goes).
    struct End: Hashable, Sendable {
        var uic: String
        var ref: String
        /// The sectors the timetable gives the train there: "A-D".
        var sectors = ""
        var name = ""
        /// The station model's key, when it has one.
        var key: String?
        var walk: Station3DPoint?
        var latitude: Double?
        var longitude: Double?
        /// Degrees clockwise from north, the way the vehicle leaves (or arrives).
        var heading: Double?
        /// The train you change from, at the boarding end.
        var via: StationTrain? {
            get { before.first }
            set { before = newValue.map { [$0] } ?? [] }
        }
        private var before: [StationTrain] = []

        init(
            uic: String,
            ref: String,
            sectors: String = "",
            name: String = "",
            key: String? = nil,
            walk: Station3DPoint? = nil,
            at c: CLLocationCoordinate2D? = nil,
            heading: Double? = nil
        ) {
            self.uic = uic; self.ref = ref; self.sectors = sectors; self.name = name; self.key = key; self.walk = walk
            latitude = c?.latitude; longitude = c?.longitude; self.heading = heading
        }
        var coordinate: CLLocationCoordinate2D? {
            guard let latitude, let longitude else { return nil }
            return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
    }

    /// The ride: the trip, its day and its two stops.
    var id: String
    var mode: Mode
    var role: Role
    var board: End
    var alight: End
    /// One trip from end to end: the coach is chosen over both ends.
    var through = true
    /// All trains of the journey that follow each other with only a change between, this one included.
    var chain: [StationTrain] = []
    var fromPublicPlan = false
    var number = ""
    var operatorName = ""
    var category = ""
    /// "IC8", "S31".
    var line = ""
    var headsign = ""
    /// Where the part of the train that you need goes, when it divides on the way.
    var section: String?
    /// The operating day, "2026-11-24".
    var day = ""
    /// When it leaves the boarding stop by the timetable, Unix seconds.
    var departure: Double?
    var delayS: Double?
    /// The engine's own forecast at the boarding stop.
    var occupancy: TrainCrowd?

    /// The end the view shows.
    var end: End { role == .board ? board : alight }
    var uic: String { end.uic }
    var ref: String { end.ref }
    var sectors: String { end.sectors }
    var isTrain: Bool { mode == .train }

    func with(role: Role) -> StationTrain {
        var t = self; t.role = role; return t
    }
}

/// How full a train is expected to be, per class, from where you board: 1 few, 2 some, 3 many people. One figure per
/// class for the whole train, not per coach: no open source has coach-level occupancy.
nonisolated struct TrainCrowd: Hashable, Sendable {
    var first: Int?
    var second: Int?
    static func forecast(_ call: Kante_V1_StopCall) -> TrainCrowd? {
        guard call.hasOccupancy else { return nil }
        let f = TrainCrowd(first: Crowding.level(call.occupancy.first), second: Crowding.level(call.occupancy.second))
        return f.first != nil || f.second != nil ? f : nil
    }

    subscript(travelClass: Int) -> Int? {
        travelClass == 1 ? first : second
    }
}
