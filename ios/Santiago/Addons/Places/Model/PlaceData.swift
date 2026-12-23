import CoreLocation
import Foundation

// The tiled places data of the web app (map-places/, docs/places-data.md): `index.json` has the tables every row
// points into and the list of tiles, and each tile file has its rows in columns (`PlaceTileFile`). Everything here is plain data, parsed off the
// main actor.

/// What a kind of place is: its group, its glyph, its rank (1 hospitals … 5 benches) and its name.
nonisolated struct MapPlaceCategory: Decodable, Hashable, Sendable {
    var group: String
    var glyph: String
    var rank: Int
    var label: String

    init(group: String, glyph: String, rank: Int, label: String) {
        self.group = group; self.glyph = glyph; self.rank = rank; self.label = label
    }

    /// Stored as `[group, glyph, rank, label]`.
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        group = try c.decode(String.self)
        glyph = try c.decode(String.self)
        rank = try c.decode(Int.self)
        label = try c.decode(String.self)
    }

    var mapGroup: MapGroup? { MapGroup(rawValue: group) }
}

/// A tile of the index: `[file name, west, south, east, north, places]`.
nonisolated struct PlaceTile: Decodable, Hashable, Sendable {
    var key: String
    var west: Double
    var south: Double
    var east: Double
    var north: Double
    var count: Int

    init(key: String, west: Double, south: Double, east: Double, north: Double, count: Int = 0) {
        self.key = key; self.west = west; self.south = south; self.east = east; self.north = north; self.count = count
    }

    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        key = try c.decode(String.self)
        west = try c.decode(Double.self)
        south = try c.decode(Double.self)
        east = try c.decode(Double.self)
        north = try c.decode(Double.self)
        count = try c.decode(Int.self)
    }

    /// Whether the tile touches the box (west, south, east, north), as the web app's `loadBox` counts it.
    func touches(_ box: GeoBox) -> Bool {
        west < box.east && east > box.west && south < box.north && north > box.south
    }
}

/// A box in degrees.
nonisolated struct GeoBox: Hashable, Sendable {
    var west: Double
    var south: Double
    var east: Double
    var north: Double

    init(west: Double, south: Double, east: Double, north: Double) {
        self.west = west; self.south = south; self.east = east; self.north = north
    }

    /// The box a map region shows, with `margin` (a fraction of its size) more on each side: the places are loaded for
    /// a quarter of the view more all around so a small pan does not wait for tiles.
    init(center: CLLocationCoordinate2D, latitudeDelta: Double, longitudeDelta: Double, margin: Double = 0) {
        let h = latitudeDelta * (1 + 2 * margin) / 2, w = longitudeDelta * (1 + 2 * margin) / 2
        self.init(west: center.longitude - w, south: center.latitude - h, east: center.longitude + w, north: center.latitude + h)
    }

    /// The box that reaches `km` to each side of a point.
    init(lon: Double, lat: Double, km: Double) {
        let h = km / 111.32, w = h / max(cos(lat * .pi / 180), 0.01)
        self.init(west: lon - w, south: lat - h, east: lon + w, north: lat + h)
    }

    /// The part of it in the other box; without room (west after east) when they do not meet.
    func clipped(to b: GeoBox) -> GeoBox {
        GeoBox(west: max(west, b.west), south: max(south, b.south), east: min(east, b.east), north: min(north, b.north))
    }

    func contains(lon: Double, lat: Double) -> Bool { lon >= west && lon <= east && lat >= south && lat <= north }
}

nonisolated struct PlaceIndex: Decodable, Sendable {
    var generated: String
    var version: String
    var sources: [String]
    var cats: [MapPlaceCategory]
    var tiles: [PlaceTile]

    /// The tiles that touch the box, those nearest to its middle first.
    func tiles(touching box: GeoBox) -> [PlaceTile] {
        let x = (box.west + box.east) / 2, y = (box.south + box.north) / 2
        func away(_ t: PlaceTile) -> Double { hypot(max(t.west - x, 0, x - t.east), max(t.south - y, 0, y - t.north)) }
        return tiles.filter { $0.touches(box) }.map { ($0, away($0)) }.enumerated()
            .sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element.0)
    }
}

/// What is known of a place besides its name (every field may be missing).
nonisolated struct MapPlaceDetails: Hashable, Sendable {
    var a: String?     // address
    var h: String?     // opening hours (OpenStreetMap's; "24/7" = day and night)
    var w: String?     // wheelchair: getting to the place (yes, limited, no)
    var tw: String?    // wheelchair toilet
    var f: String?     // fee: no, yes, mixed
    var pr: String?    // price: "CHF 1.00"
    var ft: String?    // what the fee is for
    var p: String?     // phone
    var u: String?     // website
    var l: String?     // floor
    var d: String?     // description
    var k: String?     // who may use it: customers, private, permissive, permit, key, wheelchair, unsure
    var c: Int?        // 1 = changing table
    var e: Int?        // 1 = Eurokey
    var o: String?     // run by
    var s: Int?        // source (index into the index's sources)

    mutating func set(_ key: String, _ value: PlaceTileFile.Value) {
        switch key {
        case "a": a = value.text
        case "h": h = value.text
        case "w": w = value.text
        case "tw": tw = value.text
        case "f": f = value.text
        case "pr": pr = value.text
        case "ft": ft = value.text
        case "p": p = value.text
        case "u": u = value.text
        case "l": l = value.text ?? value.number.map(String.init)
        case "d": d = value.text
        case "k": k = value.text
        case "c": c = value.number
        case "e": e = value.number
        case "o": o = value.text
        case "s": s = value.number
        default: break // a field of a newer build
        }
    }
}

/// One place: where, its category (an index into the index's `cats`), its name and details.
nonisolated struct PlaceRow: Hashable, Sendable {
    var lon: Double
    var lat: Double
    var cat: Int
    var name: String?
    var details: MapPlaceDetails?

    init(lon: Double, lat: Double, cat: Int, name: String? = nil, details: MapPlaceDetails? = nil) {
        self.lon = lon; self.lat = lat; self.cat = cat; self.name = name; self.details = details
    }
}

/// A tile file, its rows in columns (src/places.ts `tileFile`): `x`, `y` the positions in millionths of a degree, each less
/// the row before; `c` the categories as runs `[category, rows, …]`; `n` the names (0 = none); `d` per detail field the rows
/// that have it, each less the one before, and their values.
nonisolated struct PlaceTileFile: Decodable, Sendable {
    /// A value of a column: text or a number.
    enum Value: Decodable, Hashable, Sendable {
        case text(String), number(Int), other

        init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let s = try? c.decode(String.self) { self = .text(s) }
            else if let n = try? c.decode(Int.self) { self = .number(n) }
            else { self = .other }
        }

        var text: String? { if case .text(let s) = self, !s.isEmpty { return s } else { return nil } }
        var number: Int? { if case .number(let n) = self { return n } else { return nil } }
    }

    struct Field: Decodable, Sendable {
        var steps: [Int]
        var values: [Value]

        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            steps = try c.decode([Int].self)
            values = try c.decode([Value].self)
        }
    }

    var v: String
    var x: [Int]
    var y: [Int]
    var c: [Int]
    var n: [Value]
    var d: [String: Field]

    /// The rows; nil when the columns do not fit together (then nothing of the file is used).
    func rows() -> [PlaceRow]? {
        let count = x.count
        guard y.count == count, n.count == count, c.count % 2 == 0 else { return nil }
        var rows: [PlaceRow] = []
        rows.reserveCapacity(count)
        var lon = 0, lat = 0
        for r in stride(from: 0, to: c.count, by: 2) {
            let run = c[r + 1]
            guard run > 0, run <= count - rows.count else { return nil }
            for _ in 0..<run {
                let at = rows.count
                lon &+= x[at]
                lat &+= y[at]
                guard (-180_000_000...180_000_000).contains(lon), (-90_000_000...90_000_000).contains(lat) else { return nil }
                rows.append(PlaceRow(lon: Double(lon) / 1e6, lat: Double(lat) / 1e6, cat: c[r], name: n[at].text))
            }
        }
        guard rows.count == count else { return nil }
        for (key, field) in d {
            guard field.steps.count == field.values.count else { return nil }
            var i = 0
            for (j, step) in field.steps.enumerated() {
                guard step >= 0, step < count - i, j == 0 || step > 0 else { return nil }
                i += step
                rows[i].details = rows[i].details ?? MapPlaceDetails()
                rows[i].details?.set(key, field.values[j])
            }
        }
        return rows
    }
}

/// A place of a loaded tile, with what the map needs to draw and rank it.
nonisolated struct MapPlace: Identifiable, Hashable, Sendable {
    /// "<tile>:<row>"
    var id: String
    var row: PlaceRow
    var category: MapPlaceCategory
    /// Who gets the room where icons would overlap (lower first): higher rank, then earlier group, then named before
    /// unnamed (src/app/map-places.ts `featuresOf`).
    var order: Int
    var coordinate: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: row.lat, longitude: row.lon) }
    var group: MapGroup { category.mapGroup ?? .business }
    var title: String { row.name ?? category.label }

    static func == (a: MapPlace, b: MapPlace) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    init(tile: String, index: Int, row: PlaceRow, category: MapPlaceCategory) {
        id = "\(tile):\(index)"
        self.row = row
        self.category = category
        let groupOrder = MapGroup.allCases.firstIndex(of: category.mapGroup ?? .business) ?? 0
        order = category.rank * 100 + groupOrder * 2 + (row.name == nil ? 1 : 0)
    }
}

nonisolated enum PlaceParsing {
    struct UnsafeName: Error {}

    /// A build's version or a tile's key as a file name: letters, digits, `-`, `_` and `.` (never first), at most 64.
    /// Both come from the network and name files in the cache folder: anything else ("..", a "/") could leave it.
    static func isFileName(_ s: String) -> Bool {
        guard !s.isEmpty, s.utf8.count <= 64, s.utf8.first != UInt8(ascii: ".") else { return false }
        return s.utf8.allSatisfy { b in
            (b >= 0x30 && b <= 0x39) || (b >= 0x41 && b <= 0x5A) || (b >= 0x61 && b <= 0x7A) || b == 0x2D || b == 0x5F || b == 0x2E
        }
    }

    /// The index; refused when its version or one of its tiles is not a plain file name.
    static func index(_ data: Data) throws -> PlaceIndex {
        let index = try JSONDecoder().decode(PlaceIndex.self, from: data)
        guard isFileName(index.version), index.version != "index.json", index.tiles.allSatisfy({ isFileName($0.key) }) else { throw UnsafeName() }
        return index
    }

    /// A tile's file name in `map-places/`.
    static func fileName(tile key: String) -> String { "\(key).c.json" }

    /// The places of a tile file; nil when it is of another build than the index (`version`), or not as it should be.
    static func places(tile key: String, data: Data, index: PlaceIndex) throws -> [MapPlace]? {
        let file = try JSONDecoder().decode(PlaceTileFile.self, from: data)
        guard file.v == index.version, let rows = file.rows() else { return nil }
        return rows.enumerated().compactMap { i, row in
            guard row.cat >= 0, row.cat < index.cats.count else { return nil }
            return MapPlace(tile: key, index: i, row: row, category: index.cats[row.cat])
        }
    }
}
