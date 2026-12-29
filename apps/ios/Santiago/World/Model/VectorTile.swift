import Foundation

/// A value of a map feature or of a style's rule.
nonisolated enum MapValue: Hashable, Sendable {
    case none, flag(Bool), number(Double), text(String), colour(SIMD4<Float>), list([MapValue])

    var number: Double? { if case let .number(n) = self { n } else { nil } }
    var isTrue: Bool { self == .flag(true) }
}

/// One of swisstopo's vector tiles ("Mapbox Vector Tile 2"), read in one go: areas and lines with what they are. Points (the places of names) only where they are asked for.
nonisolated final class VectorTile: Sendable {
    enum Failure: Error { case damaged }
    enum Kind: UInt8, Sendable { case point = 1, line = 2, area = 3 }

    struct Feature: Sendable {
        var kind: Kind
        /// Where its keys and values are in `Layer.tags`, and its lines or rings in `Layer.lines`.
        var tags: Range<Int>, lines: Range<Int>
        /// The box round it, in the tile's numbers.
        var low: SIMD2<Int32>, high: SIMD2<Int32>
    }

    struct Layer: Sendable {
        var name = "", extent = 4096
        var keys: [String: UInt32] = [:], values: [MapValue] = [], tags: [UInt32] = []
        var features: [Feature] = []
        /// Each line or ring: from where to where in `points`. A ring's last point is not its first once more.
        var lines: [Range<Int>] = [], points: [SIMD2<Int32>] = []

        func value(_ f: Feature, _ key: UInt32?) -> MapValue {
            guard let key else { return .none }
            var i = f.tags.lowerBound
            while i + 1 < f.tags.upperBound {
                if tags[i] == key { let v = Int(tags[i + 1]); return v < values.count ? values[v] : .none }
                i += 2
            }
            return .none
        }
        func value(_ f: Feature, _ key: String) -> MapValue {
            value(f, keys[key])
        }
    }

    let layers: [String: Layer]

    /// - Parameters:
    ///   - names: the layers that are read; nil: all
    ///   - points: whether single points are read too, each a line of one
    init(_ data: Data, names: Set<String>? = nil, points: Bool = false) throws {
        layers = try data.withUnsafeBytes { all in
            var out: [String: Layer] = [:], r = Reader(all[...])
            while let (field, kind) = try r.tag() {
                guard field == 3, kind == 2 else { try r.skip(kind); continue }
                if let l = try Self.layer(r.bytes(), names, points) { out[l.name] = l }
            }
            return out
        }
    }

    /// The same tile with only some of its layers.
    static func only(_ names: Set<String>, of data: Data) throws -> Data {
        try data.withUnsafeBytes { all in
            var out = Data(), r = Reader(all[...])
            while let (field, kind) = try r.tag() {
                guard field == 3, kind == 2 else { try r.skip(kind); continue }
                let bytes = try r.bytes()
                guard try layer(bytes, names, false) != nil else { continue }
                out.append(26)
                var n = bytes.count
                while n > 127 { out.append(UInt8(n & 127 | 128)); n >>= 7 }
                out.append(UInt8(n))
                out.append(contentsOf: bytes)
            }
            return out
        }
    }

    private static func layer(_ bytes: Slice<UnsafeRawBufferPointer>, _ names: Set<String>?,
                              _ points: Bool) throws -> Layer?
    {
        var l = Layer(), features: [Slice<UnsafeRawBufferPointer>] = [], r = Reader(bytes), n: UInt32 = 0
        while let (field, kind) = try r.tag() {
            switch (field, kind) {
            case (1, 2):
                l.name = String(decoding: try r.bytes(), as: UTF8.self)
                if let names, !names.contains(l.name) { return nil }
            case (2, 2): features.append(try r.bytes())
            case (3, 2): l.keys[String(decoding: try r.bytes(), as: UTF8.self)] = n; n += 1
            case (4, 2): l.values.append(try value(r.bytes()))
            case (5, 0): l.extent = max(1, Int(truncatingIfNeeded: try r.number()))
            default: try r.skip(kind)
            }
        }
        l.features.reserveCapacity(features.count)
        for f in features { try feature(f, &l, points) }
        return l
    }

    private static func value(_ bytes: Slice<UnsafeRawBufferPointer>) throws -> MapValue {
        var r = Reader(bytes), out = MapValue.none
        while let (field, kind) = try r.tag() {
            switch (field, kind) {
            case (1, 2): out = .text(String(decoding: try r.bytes(), as: UTF8.self))
            case (2, 5): out = .number(Double(Float(bitPattern: UInt32(truncatingIfNeeded: try r.fixed(4)))))
            case (3, 1): out = .number(Double(bitPattern: try r.fixed(8)))
            case (4, 0): out = .number(Double(Int64(bitPattern: try r.number())))
            case (5, 0): out = .number(Double(try r.number()))
            case (6, 0): let v = try r
                .number(); out = .number(Double(Int64(bitPattern: v >> 1) ^ -Int64(bitPattern: v & 1)))
            case (7, 0): out = .flag(try r.number() != 0)
            default: try r.skip(kind)
            }
        }
        return out
    }

    private static func feature(_ bytes: Slice<UnsafeRawBufferPointer>, _ l: inout Layer, _ points: Bool) throws {
        var r = Reader(bytes), kind: UInt64 = 0, shape: Slice<UnsafeRawBufferPointer>?
        let tags = l.tags.count, lines = l.lines.count
        while let (field, wire) = try r.tag() {
            switch (field, wire) {
            case (2, 2): var t = Reader(try r.bytes()); while !t
                .isDone { l.tags.append(UInt32(truncatingIfNeeded: try t.number())) }
            case (3, 0): kind = try r.number()
            case (4, 2): shape = try r.bytes()
            default: try r.skip(wire)
            }
        }
        guard let kind = Kind(rawValue: UInt8(truncatingIfNeeded: kind)), kind != .point || points,
              let shape else { l.tags.removeLast(l.tags.count - tags); return }
        var g = Reader(shape), at = SIMD2<Int32>.zero, from = l.points.count, low = SIMD2<Int32>(repeating: .max),
            high = SIMD2<Int32>(repeating: .min)
        func close() {
            if l.points.count - from >= kind.rawValue { l.lines.append(from ..< l.points.count) }; from = l.points
                .count
        }
        func delta() throws
            -> Int32
        {
            let v = UInt32(truncatingIfNeeded: try g.number()); return Int32(bitPattern: v >> 1) ^
                -Int32(bitPattern: v & 1)
        }
        while !g.isDone {
            let c = try g.number(), command = c & 7
            guard command != 7 else { continue }
            guard command == 1 || command == 2, c >> 3 <= UInt64(shape.count) else { throw Failure.damaged }
            for _ in 0 ..< c >> 3 {
                at = at &+ SIMD2(try delta(), try delta())
                if command == 1 { close() }
                l.points.append(at)
                low = pointwiseMin(low, at)
                high = pointwiseMax(high, at)
            }
        }
        close()
        guard l.lines.count > lines else { l.tags.removeLast(l.tags.count - tags); return }
        l.features.append(Feature(
            kind: kind,
            tags: tags ..< l.tags.count,
            lines: lines ..< l.lines.count,
            low: low,
            high: high
        ))
    }

    /// Reads Google's "protocol buffers".
    private struct Reader {
        private let b: Slice<UnsafeRawBufferPointer>
        private var at: Int
        init(_ b: Slice<UnsafeRawBufferPointer>) {
            (self.b, at) = (b, b.startIndex)
        }
        var isDone: Bool { at >= b.endIndex }

        mutating func number() throws -> UInt64 {
            var out: UInt64 = 0, shift: UInt64 = 0
            while at < b.endIndex, shift < 64 {
                let v = b[at]
                at += 1
                out |= UInt64(v & 0x7f) << shift
                if v < 0x80 { return out }
                shift += 7
            }
            throw Failure.damaged
        }
        mutating func tag() throws -> (field: UInt64, kind: UInt64)? {
            if isDone { return nil }
            let v = try number()
            return (v >> 3, v & 7)
        }
        mutating func bytes() throws -> Slice<UnsafeRawBufferPointer> {
            let n = try number()
            guard n <= UInt64(b.endIndex - at) else { throw Failure.damaged }
            defer { at += Int(n) }
            return b[at ..< at + Int(n)]
        }
        mutating func fixed(_ n: Int) throws -> UInt64 {
            guard n <= b.endIndex - at else { throw Failure.damaged }
            defer { at += n }
            return (0 ..< n).reduce(0) { $0 | UInt64(b[at + $1]) << UInt64($1 * 8) }
        }
        mutating func skip(_ kind: UInt64) throws {
            switch kind {
            case 0: _ = try number()
            case 1: _ = try fixed(8)
            case 2: _ = try bytes()
            case 5: _ = try fixed(4)
            default: throw Failure.damaged
            }
        }
    }
}
