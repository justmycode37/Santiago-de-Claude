import CoreLocation
import Foundation

/// Copies of a survey or track session share one local Rust resource.
nonisolated final class RailHandle: Sendable {
    let id: UInt32
    init(_ id: UInt32) {
        self.id = id
    }
    deinit { _ = Rules.ask(.railway, ["release": id], as: Bool.self) }
}

/// Longitude first on the wire, like the survey.
nonisolated struct RailPoint: Codable, Sendable {
    let coordinate: CLLocationCoordinate2D
    init(_ coordinate: CLLocationCoordinate2D) {
        self.coordinate = coordinate
    }
    init(from decoder: Decoder) throws {
        var values = try decoder.unkeyedContainer()
        let longitude = try values.decode(Double.self), latitude = try values.decode(Double.self)
        coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        try values.encode(coordinate.longitude)
        try values.encode(coordinate.latitude)
    }
}

nonisolated struct RailLine: Codable, Sendable {
    var pts: [RailPoint], cum: [Double], tunnel: [Int]?
    init(_ line: LiveLine) {
        (pts, cum, tunnel) = (line.points.map(RailPoint.init), line.cum, line.levels)
    }
    var line: LiveLine { LiveLine(pts.map(\.coordinate), cum: cum, levels: tunnel) }
}

nonisolated struct TrackNet: Sendable {
    let tracks: RailTracks, facts: RailFacts
    init(_ tracks: RailTracks) {
        self.init(tracks, RailFacts())
    }
    init(_ tracks: RailTracks, _ facts: RailFacts) {
        (self.tracks, self.facts) = (tracks, facts)
    }

    struct Part: Encodable, Sendable {
        var line: RailLine, before: Double, beyond: Double, into: Bool
        init(from line: [CLLocationCoordinate2D], before: Double = 0, beyond: Double = 0) {
            self.init(from: LiveLine(line), before: before, beyond: beyond)
        }
        init(from line: LiveLine, before: Double = 0, beyond: Double = 0) {
            (self.line, self.before, self.beyond, into) = (RailLine(line), before, beyond, false)
        }
        init(to line: [CLLocationCoordinate2D], after: Double = 0, beyond: Double = 0) {
            self.init(to: LiveLine(line), after: after, beyond: beyond)
        }
        init(to line: LiveLine, after: Double = 0, beyond: Double = 0) {
            (self.line, before, self.beyond, into) = (RailLine(line), after, beyond, true)
        }
    }
    struct Lead: Codable, Sendable { var pts: [RailPoint], metres: Double }
    struct Track: Codable, Sendable { var at: RailPoint, into: Lead?, out: Lead? }

    func track(at stop: CLLocationCoordinate2D, _ parts: [Part], side: Int = 0) -> Track? {
        struct Request: Encodable {
            var id: UInt32, platforms: UInt32?, stop: RailPoint, parts: [Part], side: Int
        }
        let request = Request(id: tracks.handle.id, platforms: facts.platforms?.handle.id,
                              stop: RailPoint(stop), parts: parts, side: side)
        return Rules.ask(.railway, ["track": request])
    }

    func lay(_ line: [CLLocationCoordinate2D], from: Track?, to: Track?) -> LiveLine? {
        lay(LiveLine(line), from: from, to: to)
    }
    func lay(_ way: LiveLine, from: Track?, to: Track?) -> LiveLine? {
        struct Request: Encodable { var line: RailLine, from: Track?, to: Track? }
        let request = Request(line: RailLine(way), from: from, to: to)
        return Rules.ask(.railway, ["align": request], as: RailLine.self)?.line
    }

    func beyond(_ line: [CLLocationCoordinate2D]) -> (line: [CLLocationCoordinate2D], ends: Double?) {
        struct Request: Encodable { var id: UInt32, pts: [RailPoint] }
        struct Result: Decodable { var pts: [RailPoint], ends: Double? }
        let request = Request(id: tracks.handle.id, pts: line.map(RailPoint.init))
        let result = Rules.ask(.railway, ["beyond": request], as: Result.self)
        return (result?.pts.map(\.coordinate) ?? line, result?.ends)
    }
}
