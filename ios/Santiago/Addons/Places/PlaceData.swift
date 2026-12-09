import CoreLocation
import Foundation

// The tiled places data of the web app (map-places/, docs/places-data.md): `index.json` has the tables every row
// points into and the list of tiles, and each tile file is `{ v, rows }`. Everything here is plain data, parsed off the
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

    func contains(lon: Double, lat: Double) -> Bool { lon >= west && lon <= east && lat >= south && lat <= north }
}

nonisolated struct PlaceIndex: Decodable, Sendable {
    var generated: String
    var version: String
    var sources: [String]
    var cats: [MapPlaceCategory]
    var tiles: [PlaceTile]

    /// The tiles that touch the box.
    func tiles(touching box: GeoBox) -> [PlaceTile] { tiles.filter { $0.touches(box) } }
}

/// What is known of a place besides its name (every field may be missing).
nonisolated struct MapPlaceDetails: Decodable, Hashable, Sendable {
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
}

/// One place: where, its category (an index into the index's `cats`), its name and details.
nonisolated struct PlaceRow: Decodable, Hashable, Sendable {
    var lon: Double
    var lat: Double
    var cat: Int
    var name: String?
    var details: MapPlaceDetails?

    init(lon: Double, lat: Double, cat: Int, name: String? = nil, details: MapPlaceDetails? = nil) {
        self.lon = lon; self.lat = lat; self.cat = cat; self.name = name; self.details = details
    }

    /// Stored as `[lon, lat, category, name or 0, details?]`.
    init(from decoder: Decoder) throws {
        var c = try decoder.unkeyedContainer()
        lon = try c.decode(Double.self)
        lat = try c.decode(Double.self)
        cat = try c.decode(Int.self)
        if let n = try? c.decode(String.self) { name = n.isEmpty ? nil : n } else { _ = try? c.decode(Int.self) }
        details = c.isAtEnd ? nil : try? c.decode(MapPlaceDetails.self)
    }
}

nonisolated struct PlaceTileFile: Decodable, Sendable {
    var v: String
    var rows: [PlaceRow]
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

    /// The places of a tile file; nil when it is of another build than the index (`version`).
    static func places(tile key: String, data: Data, index: PlaceIndex) throws -> [MapPlace]? {
        let file = try JSONDecoder().decode(PlaceTileFile.self, from: data)
        guard file.v == index.version else { return nil }
        return file.rows.enumerated().compactMap { i, row in
            guard row.cat >= 0, row.cat < index.cats.count else { return nil }
            return MapPlace(tile: key, index: i, row: row, category: index.cats[row.cat])
        }
    }
}
