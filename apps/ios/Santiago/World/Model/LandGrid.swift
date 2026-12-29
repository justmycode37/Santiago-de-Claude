import CoreLocation
import Foundation

/// Where the tiles of the land lie: swisstopo's terrain is cut in degrees (two tiles at level 0, rows counted from the south).
nonisolated enum LandGrid {
    /// Metres the land of a level is off by, as its file has it. Measured against the finest it is about half to two thirds of that.
    static func nominal(_ level: Int) -> Double {
        77067 / Double(1 << level)
    }
    /// Metres from north to south, of a tile of a level.
    static func span(_ level: Int) -> Double {
        20_015_087 / Double(1 << level)
    }

    /// The tile a place is in.
    static func key(_ level: Int, _ p: CLLocationCoordinate2D) -> TileKey {
        let n = Double(1 << level)
        return TileKey(level, Int((p.longitude + 180) / 180 * n), Int((p.latitude + 90) / 180 * n))
    }
    static func parent(_ k: TileKey,
                       up: Int = 1) -> TileKey
    {
        TileKey(Int(k.level) - up, Int(k.x) >> up, Int(k.y) >> up)
    }
    /// North-west, north-east, south-west, south-east.
    static func child(_ k: TileKey, _ quarter: Int) -> TileKey {
        TileKey(
            Int(k.level) + 1,
            Int(k.x) * 2 + quarter & 1,
            Int(k.y) * 2 + 1 - quarter >> 1
        )
    }

    /// On Mercator's square, 0…1, y to the south.
    static func rect(_ k: TileKey) -> MercatorRect {
        let n = Double(1 << Int(k.level))
        return MercatorRect(west: Double(k.x) / (2 * n), north: LocalFrame.y(Double(k.y + 1) / n * 180 - 90),
                            east: Double(k.x + 1) / (2 * n), south: LocalFrame.y(Double(k.y) / n * 180 - 90))
    }

    /// The tiles of a level there may be any of: swisstopo's land reaches some 40 km beyond the borders.
    static func bounds(_ level: Int) -> (x: ClosedRange<Int>, y: ClosedRange<Int>) {
        let up = 10 - level
        func low(_ v: Int) -> Int {
            up >= 0 ? v >> up : v << -up
        }
        func high(_ v: Int) -> Int {
            up >= 0 ? v >> up : (v + 1) << -up - 1
        }
        return (low(1055) ... high(1086), low(770) ... high(785))
    }
    /// Where all of it ends, on Mercator's square.
    static let ends: MercatorRect = {
        let b = bounds(10), a = rect(TileKey(10, b.x.lowerBound, b.y.upperBound)), c = rect(TileKey(
            10,
            b.x.upperBound,
            b.y.lowerBound
        ))
        return MercatorRect(west: a.west, north: a.north, east: c.east, south: c.south)
    }()
    static func exists(_ k: TileKey) -> Bool {
        let b = bounds(Int(k.level))
        return k.level <= 18 && b.x.contains(Int(k.x)) && b.y.contains(Int(k.y))
    }
}

nonisolated struct MercatorRect: Sendable, Equatable {
    var west: Double, north: Double, east: Double, south: Double
    var width: Double { east - west }
    var height: Double { south - north }
    func holds(_ x: Double, _ y: Double) -> Bool {
        x >= west && x < east && y >= north && y < south
    }
    func meets(_ r: MercatorRect) -> Bool {
        west < r.east && r.west < east && north < r.south && r.north < south
    }
    func with(_ r: MercatorRect) -> MercatorRect {
        MercatorRect(
            west: min(west, r.west),
            north: min(north, r.north),
            east: max(east, r.east),
            south: max(south, r.south)
        )
    }
    func common(_ r: MercatorRect) -> MercatorRect {
        MercatorRect(
            west: max(west, r.west),
            north: max(north, r.north),
            east: min(east, r.east),
            south: min(south, r.south)
        )
    }
}
