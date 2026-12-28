import Foundation

/// A reference photo of a stop: whose it is and its fingerprint (the web app's `stop-images/`, tools/build_stop_images.py).
nonisolated struct StopPhoto: Sendable {
    /// "commons", "panoramax", "mapillary".
    var source: String
    /// How it is known to show the stop: "wd", "cat", "osm" (named for it), "geo", "mly", "pnx" (taken beside it).
    var provenance: String
    var edge: Int?
    /// Where its camera looked, degrees.
    var heading: Double?
    var ref: String
    var credit: String
    var licence: String
    var values: [Float]
    private var length: Float

    init(
        source: String,
        provenance: String,
        edge: Int?,
        heading: Double?,
        ref: String,
        credit: String,
        licence: String,
        fingerprint: [Int8]
    ) {
        self.source = source; self.provenance = provenance; self.edge = edge; self.heading = heading
        self.ref = ref; self.credit = credit; self.licence = licence
        values = fingerprint.map(Float.init)
        let n = values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        length = n > 0 ? n : 1
    }

    var isNamedForTheStop: Bool { provenance == "wd" || provenance == "cat" || provenance == "osm" }

    /// Cosine of this photo's fingerprint and a picture's (which has length 1).
    func similarity(_ q: [Float]) -> Double {
        var s: Float = 0
        for i in 0 ..< min(q.count, values.count) { s += q[i] * values[i] }
        return Double(s / length)
    }

    /// The small copy to show and the photo's own page.
    var links: (thumb: URL?, page: URL?) { Self.links(ref) }

    static func links(_ ref: String) -> (thumb: URL?, page: URL?) {
        if let m = ref.prefixMatch(of: #/t:([0-9a-f]{16}):/#) {
            return (
                StopImagesSource.base.appending(path: "thumbs/\(m.output.1).webp"),
                links(String(ref[m.range.upperBound...])).page
            )
        }
        let kind = ref.prefix(2), rest = String(ref.dropFirst(2))
        func web(_ s: String) -> URL? {
            URL(string: s).flatMap { $0.scheme == "https" ? $0 : nil }
        }
        switch kind {
        case "c:":
            let parts = rest.split(separator: "/")
            return (web("https://upload.wikimedia.org/wikipedia/commons/thumb/" + rest),
                    parts.count > 2 ? web("https://commons.wikimedia.org/wiki/File:" + parts[2]) : nil)
        case "p:":
            let m = rest.firstMatch(of: #/\/derivat\w*\/(\w\w)\/(\w\w)\/(\w\w)\/(\w\w)\/([\w-]+)\//#)
            // (the site has a copy of its own of each of these, "t:": the photo's server is asked for nothing)
            return (
                nil,
                m
                    .flatMap {
                        web(
                            "https://api.panoramax.xyz/#focus=pic&pic=\($0.output.1)\($0.output.2)\($0.output.3)\($0.output.4)-\($0.output.5)"
                        )
                    }
            )
        case "m:":
            return (nil, web("https://www.mapillary.com/app/?pKey=" + rest))
        default:
            return (nil, nil)
        }
    }
}

nonisolated enum StopImagesSource {
    static let base = URL(string: "https://justmycode37.github.io/Santiago-de-Claude/stop-images/")!
}

/// What an edge of a stop is served by: its lines and where they go.
nonisolated struct StopLines: Sendable {
    var edge: Int?
    var lines: Set<String>
    var destinations: [String]
}

nonisolated struct StopImagesTile: Sendable {
    var photos: [Int: [StopPhoto]] = [:]
    var lines: [Int: [StopLines]] = [:]
}

/// Which tiles of 0.02° there are and in which pack file each is (`stop-images/index.js`).
nonisolated struct StopImagesIndex: Sendable {
    var size: Double
    var tiles: Set<String>
    var packs: Set<String>

    init?(script: Data) {
        struct Raw: Decodable { var tile: Double?; var tiles: [String: Int]; var packs: [String] }
        guard let json = Self.json(script),
              let raw = try? JSONDecoder().decode(Raw.self, from: json) else { return nil }
        size = raw.tile ?? 0.1
        guard size > 0.001, size < 1 else { return nil }
        tiles = Set(raw.tiles.keys)
        packs = Set(raw.packs)
    }

    /// The object of `window.X = {…};`.
    private static func json(_ d: Data) -> Data? {
        guard let a = d.firstIndex(of: UInt8(ascii: "{")), let b = d.lastIndex(of: UInt8(ascii: "}")),
              a < b else { return nil }
        return d[a ... b]
    }

    /// The tiles that touch a box, each with its pack.
    func tiles(west: Double, south: Double, east: Double, north: Double) -> [(key: String, pack: String)] {
        guard west <= east, south <= north, east - west < 1, north - south < 1 else { return [] }
        var out: [(String, String)] = []
        for la in Int((south / size).rounded(.down)) ... Int((north / size).rounded(.down)) {
            for lo in Int((west / size).rounded(.down)) ... Int((east / size).rounded(.down)) {
                let key = "\(la)_\(lo)"
                guard tiles.contains(key),
                      let pack = (0 ... 8).lazy.map({ "\($0)_\(la >> $0)_\(lo >> $0)" }).first(where: packs.contains)
                else { continue }
                out.append((key, pack))
            }
        }
        return out
    }

    /// A pack file: `STOP_IMAGES_TILE("key",{…})` over and over.
    static func tiles(pack: Data) -> [String: StopImagesTile] {
        var out: [String: StopImagesTile] = [:]
        let mark = Data("STOP_IMAGES_TILE(\"".utf8)
        var starts: [Data.Index] = [], from = pack.startIndex
        while let r = pack.range(of: mark, in: from ..< pack.endIndex) {
            starts.append(r.upperBound)
            from = r.upperBound
        }
        for (i, a) in starts.enumerated() {
            let end = i + 1 < starts.count ? starts[i + 1] - mark.count : pack.endIndex
            guard let q = pack[a ..< end].firstIndex(of: UInt8(ascii: "\"")), let body = json(pack[q ..< end]),
                  let raw = try? JSONDecoder().decode(RawTile.self, from: body) else { continue }
            var tile = StopImagesTile()
            for (uic, ps) in raw.s ?? [:] { if let n = Int(uic) { tile.photos[n] = ps.map(\.photo) } }
            for (uic, ls) in raw.d ?? [:] { if let n = Int(uic) { tile.lines[n] = ls.map(\.lines) } }
            out[String(decoding: pack[a ..< q], as: UTF8.self)] = tile
        }
        return out
    }

    private struct RawTile: Decodable { var s: [String: [RawPhoto]]?; var d: [String: [RawLines]]? }

    /// [source, provenance, edge, heading, ref, credit, licence, fingerprint in base64]
    private struct RawPhoto: Decodable {
        var photo: StopPhoto
        init(from d: Decoder) throws {
            var c = try d.unkeyedContainer()
            let src = try c.decode(String.self), prov = try c.decode(String.self)
            let edge = try c.decodeIfPresent(Int.self), head = try c.decodeIfPresent(Double.self)
            let ref = try c.decode(String.self), credit = try c.decode(String.self), licence = try c.decode(String.self)
            let bytes = Data(base64Encoded: try c.decode(String.self)) ?? Data()
            photo = StopPhoto(
                source: src,
                provenance: prov,
                edge: edge,
                heading: head,
                ref: ref,
                credit: credit,
                licence: licence,
                fingerprint: bytes.map { Int8(bitPattern: $0) }
            )
        }
    }

    /// [edge, "10 12", "Bern, Bahnhof|Köniz, Schliern"]
    private struct RawLines: Decodable {
        var lines: StopLines
        init(from d: Decoder) throws {
            var c = try d.unkeyedContainer()
            let edge = try c.decodeIfPresent(Int.self), ls = try c.decode(String.self),
                dests = try c.decode(String.self)
            lines = StopLines(edge: edge, lines: Set(ls.split(separator: " ").map { SignText.norm(String($0)) }),
                              destinations: dests.isEmpty ? [] : dests.split(separator: "|").map(String.init))
        }
    }
}
