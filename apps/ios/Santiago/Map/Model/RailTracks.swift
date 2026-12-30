import CoreLocation
import Foundation
import simd

/// The middle line of every track of Switzerland with its height above the sea, in tunnels and on bridges too (swisstopo's swissTLM3D; `apps/ios/scripts/make-rails.py` makes the file and tells
/// what is in it): what a train's height is taken from.
nonisolated struct RailTracks: Sendable {
    struct Kind: OptionSet, Sendable {
        let rawValue: UInt8
        static let bridge = Kind(rawValue: 1), under = Kind(rawValue: 2), inside = Kind(rawValue: 4),
                   tram = Kind(rawValue: 8), rack = Kind(rawValue: 16), funicular = Kind(rawValue: 32)
    }
    /// A track beside a place. `point`: the one of all points it lies after.
    struct Spot: Sendable { var line: Int32, point: Int32, kind: Kind, sea: Double, away: Double, along: Double }

    let handle: RailHandle
    let count: Int, pointCount: Int

    init?(_ file: Data) {
        struct Open: Encodable { var files: [Data], ids = false }
        struct Graph: Decodable { var id: UInt32, count: Int, points: Int }
        guard let graph = Rules.ask(.railway, ["open": Open(files: [file])], as: Graph.self) else { return nil }
        (handle, count, pointCount) = (RailHandle(graph.id), graph.count, graph.points)
    }

    struct Place: Decodable, Sendable {
        var line: Int32, point: Int, t: Double, away: Double, toward: SIMD2<Double>
        var index: Int32, kind: UInt8, sea: Double, along: Double, at: RailPoint
    }
    private struct Nearby: Encodable {
        var id: UInt32, point: RailPoint, room: Double, toward: SIMD2<Double>?
    }
    func places(near c: CLLocationCoordinate2D, room: Double, toward: SIMD2<Double>? = nil) -> [Place] {
        Rules.ask(.railway, ["near": Nearby(id: handle.id, point: RailPoint(c), room: room, toward: toward)]) ?? []
    }
    func near(_ c: CLLocationCoordinate2D, toward: SIMD2<Double>, room: Double, into out: inout [Spot]) {
        out = places(near: c, room: room, toward: toward).map { p in
            Spot(line: p.line, point: p.index, kind: Kind(rawValue: p.kind), sea: p.sea, away: p.away, along: p.along)
        }
    }
    private struct Samples: Decodable { var points: [SIMD3<Int32>], kind: UInt8 }
    private func samples(_ line: Int32) -> Samples? {
        Rules.ask(.railway, ["samples": ["id": Int(handle.id), "line": Int(line)]])
    }
    func points(of line: Int32) -> ArraySlice<SIMD3<Int32>> {
        (samples(line)?.points ?? [])[...]
    }
    func kind(of line: Int32) -> Kind {
        Kind(rawValue: samples(line)?.kind ?? 0)
    }

    // MARK: Once in memory

    /// The app's own, some 12 MB, for whoever needs it to keep: read once, away from the main thread, for all who have it at the same time, and gone with the last of them. nil without an app round this.
    static func load() async -> RailTracks? {
        await app.get()
    }
    private static let app = Shared {
        (Bundle.main.url(forResource: "rails", withExtension: "bin", subdirectory: "Data/Map") ?? Bundle.main.url(
            forResource: "rails",
            withExtension: "bin"
        ))
        .flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }.flatMap(RailTracks.init)
    }

    /// Whoever has the tracks has this too: as long as it lives they are in memory.
    private final class Kept: Sendable {
        let tracks: RailTracks
        init(_ tracks: RailTracks) {
            self.tracks = tracks
        }
    }
    private var kept: Kept?
    /// Whether both are the same ones in memory, not only alike.
    static func isOne(_ a: RailTracks, _ b: RailTracks) -> Bool {
        a.handle === b.handle
    }
    private init(kept: Kept) {
        self = kept.tracks; self.kept = kept
    }

    actor Shared {
        private weak var kept: Kept?
        private var reading: Task<Kept?, Never>?
        private let read: @Sendable () async -> RailTracks?
        init(_ read: @escaping @Sendable @concurrent () async -> RailTracks?) {
            self.read = read
        }

        func get() async -> RailTracks? {
            if let kept { return RailTracks(kept: kept) }
            let task = reading ?? Task { [read] in await read().map { Kept($0) } }
            reading = task
            let new = await task.value
            // (it holds them itself for as long as it is kept)
            if reading == task { (reading, kept) = (nil, new) }
            return new.map { RailTracks(kept: $0) }
        }
    }
}
