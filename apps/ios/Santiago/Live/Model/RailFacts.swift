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

/// What the survey knows of the tracks along a way, every `step` metres: how high they are, and how fast trains may go there. By that Rust has them run (`vehicle_map::run`, whose step this is).
nonisolated final class WaySurvey: Sendable {
    static let step = 40.0
    /// Metres above the sea; not a number where no track is known.
    let sea: [Float]
    /// Steps of 5 km/h; 0: not known.
    let limits: [UInt8]
    /// The same; nil: nothing is known.
    var known: [UInt8]? { limits.contains { $0 > 0 } ? limits : nil }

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
