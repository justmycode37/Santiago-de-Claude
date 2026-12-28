import CoreLocation
import Foundation
import simd

/// Where the stations with a model are, for the map to know which one it is at.
nonisolated struct LevelPlaces: Sendable {
    private struct Place { var key: String, frame: LocalFrame, reach: Double }
    private let all: [Place]

    /// - Parameter key: the model of a station, by its number
    init(_ stations: StationFile, key: (String) -> String?) {
        all = stations.rows.compactMap { r in key(String(r.number / 10)).map { Place(
            key: $0,
            frame: r.frame,
            reach: r.reach
        ) } }
    }

    /// Metres round a station's middle it is looked for at least, and beyond what the survey has of it.
    private static let room = 120.0

    /// The station one looks at: the one whose middle is nearest for its size.
    func key(at c: CLLocationCoordinate2D) -> String? {
        all.lazy.compactMap { p -> (key: String, share: Double)? in
            let share = simd_length(p.frame.metres(c)) / (p.reach + Self.room)
            return share < 1 ? (p.key, share) : nil
        }.min { $0.share < $1.share }?.key
    }
}
