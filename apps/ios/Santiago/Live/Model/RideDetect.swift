import CoreLocation
import Foundation

/// A stop of a candidate trip: its seq, how far along the trip's way (km), and its live times (unix s).
nonisolated struct RideStop: Encodable, Sendable, Equatable {
    var seq: Int
    var km: Double
    var arr: Double?
    var dep: Double?
}

/// A trip the traveller may be on: a ride of the journey as it is laid out here, or a whole one as the engine answers it (`OnboardModel.candidate`).
nonisolated struct RideCandidate: Sendable {
    /// `tripID|serviceDate`
    var key: String
    /// One of the journey's own rides.
    var planned = false
    /// Its times come from a live feed (else the timetable's: more slack).
    var live = false
    /// A ride of the journey that does not run: nobody sits in it. A whole `trip` says so itself.
    var cancelled = false
    /// Its way on the roads or rails, and its stops along it (in order, km increasing).
    var path = LiveLine([])
    var stops: [RideStop] = []
    /// Where its way and its stops are is worked out in the shared rules.
    var trip: Whole?

    struct Whole: Encodable, Sendable, Equatable {
        struct Call: Encodable, Sendable, Equatable {
            var seq: UInt32, arr: UInt32?, dep: UInt32?, skipped: Bool, station: String, ll: [Double]?
        }
        var line: String, cancelled: Bool, path: String, pathAt: [UInt32], calls: [Call]
    }
}

/// `match`: how well the fixes fit a trip. `score`: the median seconds between you and its vehicle (lower is better);
/// `boardSeq`: the last stop behind the first fix (you boarded there or before); `lastSeq` / `nextSeq`: the stops behind and
/// ahead of the last fix; `km`: where the last fix is along the trip's way.
nonisolated struct RideMatch: Decodable, Sendable, Equatable {
    var key: String
    var score: Double
    var boardSeq: Int
    var lastSeq: Int
    var nextSeq: Int?
    var km: Double
}

/// The index refers to the original list of candidates, even after ranking and removing duplicates.
nonisolated struct RideRanked: Decodable, Sendable {
    var index: Int, match: RideMatch, score: Double, track: Bool
    var distM: Double?, turn: Double?, toward: Bool?
}

nonisolated enum RidePace: String, Decodable, Sendable { case still, walk, vehicle }

nonisolated struct RideRanking: Decodable, Sendable {
    var ranked: [RideRanked]
    var sure: Bool, moving: Bool, pace: RidePace
}

/// Ride detection runs entirely on the phone. Fixes and the clock use milliseconds, stop times use seconds.
nonisolated enum RideDetect {
    struct Motion: Decodable, Sendable { var dispM: Double, speed: Double, spanMs: Double }
    struct Decision: Decodable, Sendable {
        enum Kind: String, Decodable, Sendable { case none, still, unsure, planned, ride }
        var kind: Kind
        var key: String?, score: Double?, strong: Bool?
        var index: Int?, match: RideMatch?
    }
    struct Detection: Decodable, Sendable {
        var indices: [Int], heading: Double?, motion: Motion?
        var decision: Decision
    }
    struct Snapshot: Decodable, Sendable {
        var match: RideMatch
        var distM: Double?, turn: Double?, toward: Bool?
    }

    private static func ll(_ p: CLLocationCoordinate2D) -> [Double] {
        [p.longitude, p.latitude]
    }

    private struct Fix: Encodable {
        var ll: [Double], t: Double, acc: Double, speed: Double?, course: Double?
    }
    private struct Candidate: Encodable {
        var key: String, planned: Bool, live: Bool, cancelled: Bool, path: [[Double]], stops: [RideStop]
        var trip: RideCandidate.Whole?
    }
    private struct Question: Encodable {
        var ask: String, fixes: [Fix], now: Double, cands: [Candidate]
        var dest: [Double]?, crowded: Bool?, watch: RideWatch.Event?, pick: NearVehicles.Search?
    }

    static func ask<T: Decodable>(
        _ ask: String, _ fixes: [LiveFix], _ cands: [RideCandidate], _ now: Double,
        dest: CLLocationCoordinate2D? = nil, crowded: Bool? = nil, watch: RideWatch.Event? = nil,
        pick: NearVehicles.Search? = nil
    ) -> T? {
        Rules.ask(.ride, Question(
            ask: ask,
            fixes: fixes.map { Fix(
                ll: ll($0.coordinate),
                t: $0.time,
                acc: $0.accuracy,
                speed: $0.speed,
                course: $0.course
            ) },
            now: now,
            cands: cands.map { Candidate(key: $0.key, planned: $0.planned, live: $0.live, cancelled: $0.cancelled,
                                         path: $0.path.points.map(ll), stops: $0.stops, trip: $0.trip) },
            dest: dest.map(ll), crowded: crowded, watch: watch, pick: pick
        ))
    }

    static func detect(_ fixes: [LiveFix], _ cands: [RideCandidate] = [], now: Double) -> Detection? {
        ask("detect", fixes, cands, now)
    }

    static func rank(_ fixes: [LiveFix], _ cands: [RideCandidate], now: Double,
                     dest: CLLocationCoordinate2D? = nil) -> RideRanking?
    {
        ask("rank", fixes, cands, now, dest: dest)
    }

    static func snapshot(_ fixes: [LiveFix], _ c: RideCandidate, now: Double) -> Snapshot? {
        ask("snapshot", fixes, [c], now)
    }

    static func nearby(_ fixes: [LiveFix], _ c: RideCandidate, now: Double,
                       dest: CLLocationCoordinate2D?) -> Snapshot?
    {
        ask("nearby", fixes, [c], now, dest: dest)
    }
}
