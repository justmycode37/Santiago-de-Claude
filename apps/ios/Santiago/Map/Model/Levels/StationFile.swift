import CoreLocation
import Foundation
import simd

/// Where the stations of the country are, from the table of the file of all of them (`apps/ios/scripts/world-stations`; the format is in `apps/ios/docs/world-stations.md`).
nonisolated struct StationFile: Sendable {
    enum Failure: Error { case notStations, damaged }

    struct Row: Sendable {
        let place: CLLocationCoordinate2D, frame: LocalFrame
        /// Metres above the sea its heights are counted from.
        let level: Double
        /// How far it reaches from its middle, and its lowest and highest point over `level`, metres.
        let reach: Double, low: Double, high: Double
        let number: Int
        fileprivate let at: Int, packed: Int, raw: Int
    }

    let rows: [Row]
    /// The surveyed buildings (the first 48 bits of their number) the stations have themselves, with the station each belongs to: sorted.
    let own: [(key: UInt64, row: Int)]
    /// Metres of one step.
    let step: Float
    private let data: Data

    private static let head = 32, row = 64, id = 10

    init(_ data: Data) throws {
        guard data.count >= Self.head else { throw Failure.notStations }
        func at<T: BitwiseCopyable>(_ i: Int, _: T.Type = T.self) -> T {
            data.withUnsafeBytes { $0.loadUnaligned(
                fromByteOffset: i,
                as: T.self
            ) }
        }
        guard at(0, UInt32.self) == 0x3154_5353, at(4, UInt32.self) == 2 else { throw Failure.notStations }
        let count = Int(at(8, UInt32.self)), ids = Int(at(12, UInt32.self))
        step = at(20)
        guard count < 100_000, ids < 1_000_000, data.count >= Self.head + count * Self.row + ids * Self.id,
              step > 0 else { throw Failure.damaged }
        rows = try (0 ..< count).map { i in
            let o = Self.head + i * Self.row, place = CLLocationCoordinate2D(latitude: at(o + 8), longitude: at(o))
            let start = Int(at(o + 32, UInt32.self)), packed = Int(at(o + 36, UInt32.self)), raw = Int(at(
                o + 40,
                UInt32.self
            ))
            guard CLLocationCoordinate2DIsValid(place), start + packed <= data.count,
                  raw < 1 << 24 else { throw Failure.damaged }
            return Row(
                place: place,
                frame: LocalFrame(place),
                level: Double(at(o + 16, Float.self)),
                reach: Double(at(o + 20, Float.self)),
                low: Double(at(o + 24, Float.self)),
                high: Double(at(o + 28, Float.self)),
                number: Int(at(o + 44, UInt32.self)),
                at: start,
                packed: packed,
                raw: raw
            )
        }
        own = try (0 ..< ids).map { i in
            let o = Self.head + count * Self.row + i * Self.id, row = Int(at(o + 6, UInt32.self))
            guard row < count else { throw Failure.damaged }
            return (UInt64(at(o, UInt32.self)) | UInt64(at(o + 4, UInt16.self)) << 32, row)
        }
        self.data = data
    }

    /// The app's own.
    static func bundled(_ name: String = "stations") -> StationFile? {
        (Bundle.main.url(forResource: name, withExtension: "bin") ?? Bundle.main.url(
            forResource: name,
            withExtension: "bin",
            subdirectory: "Stations"
        ))
        .flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }.flatMap { try? StationFile($0) }
    }

}
