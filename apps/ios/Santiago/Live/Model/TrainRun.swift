import CoreLocation
import Foundation

/// How fast trains may go on each of the survey's tracks (OpenStreetMap's `maxspeed`; `scripts/make-rail-speeds.py` makes the file and tells what is in it).
nonisolated struct RailSpeeds: Sendable {
    let handle: RailHandle

    init?(_ file: Data, for tracks: RailTracks) {
        struct Table: Encodable { var file: Data, points: Int }
        let table = Table(file: file, points: tracks.pointCount)
        guard let id = Rules.ask(.railway, ["speeds": table], as: UInt32.self) else { return nil }
        handle = RailHandle(id)
    }
}

/// The tracks trains stand on at platforms whose boarding point is nearer to another one, or not clearly beside its own (`scripts/make-platform-tracks.py` makes the file and tells what is in it).
nonisolated struct PlatformTracks: Sendable {
    let handle: RailHandle

    init?(_ file: Data, for tracks: RailTracks) {
        struct Table: Encodable { var file: Data, points: Int, lines: Int }
        let table = Table(file: file, points: tracks.pointCount, lines: tracks.count)
        guard let id = Rules.ask(.railway, ["platforms": table], as: UInt32.self) else { return nil }
        handle = RailHandle(id)
    }

    subscript(_ c: CLLocationCoordinate2D) -> [Int32] {
        struct Lookup: Encodable { var id: UInt32, point: RailPoint }
        return Rules.ask(.railway, ["lookup": Lookup(id: handle.id, point: RailPoint(c))]) ?? []
    }
}

/// What is known of the survey's tracks beside where they are. Each is nil where there is no such file.
nonisolated struct RailFacts: Sendable {
    var speeds: RailSpeeds?, platforms: PlatformTracks?

    static func app(_ tracks: RailTracks) -> RailFacts {
        func file(_ name: String) -> Data? {
            (Bundle.main.url(
                forResource: name,
                withExtension: "bin",
                subdirectory: "Data/Map"
            ) ?? Bundle.main.url(forResource: name, withExtension: "bin")).flatMap { try? Data(contentsOf: $0) }
        }
        return RailFacts(
            speeds: file("rail-speeds").flatMap { RailSpeeds($0, for: tracks) },
            platforms: file("platform-tracks").flatMap { PlatformTracks($0, for: tracks) }
        )
    }
}

/// What the survey knows of the tracks along a way, every `step` metres: how high they are, and how fast trains may go there.
nonisolated final class WaySurvey: Sendable {
    static let step = 40.0
    /// Metres above the sea; not a number where no track is known.
    let sea: [Float]
    /// Steps of 5 km/h; 0: not known.
    let limits: [UInt8]

    init(sea: [Float], limits: [UInt8]) {
        (self.sea, self.limits) = (sea, limits)
    }

    static func read(_ lines: [LiveLine], _ tracks: RailTracks, _ speeds: RailSpeeds?) -> [WaySurvey?] {
        struct Request: Encodable { var id: UInt32, speeds: UInt32?, step: Double, lines: [RailLine] }
        struct Sample: Decodable { var sea: [Float?], limits: [UInt8] }
        let request = Request(
            id: tracks.handle.id,
            speeds: speeds?.handle.id,
            step: step,
            lines: lines.map(RailLine.init)
        )
        let result = Rules.ask(.railway, ["surveys": request], as: [Sample?].self) ?? []
        return result.map { sample in
            sample.map { WaySurvey(sea: $0.sea.map { $0 ?? .nan }, limits: $0.limits) }
        }
    }

    convenience init?(_ line: LiveLine, _ tracks: RailTracks, _ speeds: RailSpeeds?) {
        guard let sample = Self.read([line], tracks, speeds).first ?? nil else { return nil }
        self.init(sea: sample.sea, limits: sample.limits)
    }

    /// How high it is so many metres along the way.
    func sea(at metres: Double) -> Double? {
        guard !sea.isEmpty, metres > -Self.step, metres < Double(sea.count) * Self.step else { return nil }
        let h = sea[min(sea.count - 1, max(0, Int((metres / Self.step).rounded())))]
        return h.isNaN ? nil : Double(h)
    }
}

nonisolated extension RideWay {
    /// How high the survey has the track so many metres along the ways; nil: not known.
    func sea(at metres: Double) -> Double? {
        if metres < 0, let behind { return behind.survey?.sea(at: back + metres) }
        if metres > length, let next { return next.survey?.sea(at: metres - length) }
        return now.survey?.sea(at: metres)
    }
}

/// How a train runs from one stop to the next, as those who drive it do: away from the platform as its engine can, as fast as the line lets it, slower where that is slower, and braking into the
/// stop. As a share of the way for each share of the time: all of it is as much slower than the fastest run as the timetable leaves (measured on 820 hops: some 9 %, the same on short and long ones).
nonisolated final class TrainRun: Sendable, Equatable {
    let id: Int
    /// A ride log stores the original three arrays, independent of process-local handles.
    let table: [[Double]]
    static func == (a: TrainRun, b: TrainRun) -> Bool {
        a === b || a.table == b.table
    }

    private struct Survey: Encodable { var from: Double, to: Double, step: Double, limits: [UInt8] }
    private struct Request: Encodable { var motion: HopMotion, seconds: Double, known: Survey? }
    private struct Result: Decodable { var id: Int, table: [[Double]] }

    init?(_ motion: HopMotion, seconds: Double, known: (from: Double, to: Double, survey: WaySurvey)?) {
        let survey = known.map { Survey(from: $0.from, to: $0.to, step: WaySurvey.step, limits: $0.survey.limits) }
        let request = Request(motion: motion, seconds: seconds, known: survey)
        guard let result: Result = Rules.ask(.vehicleMap, ["run": ["make": request]]) else { return nil }
        (id, table) = (result.id, result.table)
    }

    init?(table t: [[Double]]) {
        guard let result: Result = Rules.ask(.vehicleMap, ["run": ["restore": t]]) else { return nil }
        (id, table) = (result.id, result.table)
    }

    deinit {
        _ = Rules.ask(.vehicleMap, ["run": ["close": id]], as: Bool.self)
    }

    func share(_ f: Double) -> Double {
        struct Sample: Encodable { var id: Int, f: Double }
        return Rules.ask(.vehicleMap, ["run": ["share": Sample(id: id, f: f)]]) ?? f
    }
}

/// The runs of the trains of the last answers: each is worked out once for a way and a time.
nonisolated struct TrainRuns {
    private struct Name: Hashable { var path: EncodedPath?, start: Double, end: Double, metres: Double, accel: Double,
                                        seconds: Int
    }
    private var made: [Name: TrainRun] = [:], old: [Name: TrainRun] = [:]
    private static let most = 600

    private struct Timing: Encodable { var dep: Double, arr: Double, motion: HopMotion? }
    private struct Request: Encodable { var likely: Bool, standing: Bool, now: Timing, next: Timing? }

    mutating func run(_ v: VehicleHop) -> VehicleHop {
        let request = Request(
            likely: v.isLikely, standing: v.standing,
            now: Timing(dep: v.dep, arr: v.arr, motion: v.way?.motion),
            next: v.onward.map { Timing(dep: $0.dep, arr: $0.arr, motion: $0.way.motion) }
        )
        guard let times: [Double] = Rules.ask(.vehicleMap, ["run": ["times": request]]) else { return v }
        var v = v
        v.arr = times[0]
        if !v.standing, let w = v.way { v.way = run(w, seconds: v.arr - v.dep) }
        if var o = v.onward {
            (o.dep, o.arr) = (times[1], times[2])
            o.way = run(o.way, seconds: o.arr - o.dep)
            v.onward = o
        }
        return v
    }

    /// The way with its run. - Parameter seconds: from stop to stop
    private mutating func run(_ w: HopWayData, seconds: Double) -> HopWayData {
        guard var m = w.motion else { return w }
        // (what a second changes of an hour is not seen)
        let round = max(1, (seconds / 100).rounded(.down)), name = Name(
            path: w.path,
            start: w.start,
            end: w.end,
            metres: m.lenM,
            accel: m.accel,
            seconds: Int((seconds / round).rounded() * round)
        )
        guard let run = made[name] ?? old[name] ?? TrainRun(
            m,
            seconds: Double(name.seconds),
            known: w.path?.survey.map { (w.start, w.end, $0) }
        ) else { return w }
        // (in turn: those of the trains in the picture are asked for with each answer)
        if made.count > Self.most { (old, made) = (made, [:]) }
        made[name] = run
        m.run = run
        var w = w
        w.motion = m
        return w
    }
}
