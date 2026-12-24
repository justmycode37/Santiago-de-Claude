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

        @inline(__always) func value(_ f: Feature, _ key: UInt32?) -> MapValue {
            guard let key else { return .none }
            return value(f, keyID: key)
        }

        @inline(__always) func value(_ f: Feature, keyID key: UInt32) -> MapValue {
            var i = max(0, f.tags.lowerBound)
            let end = min(tags.count, f.tags.upperBound)
            while i + 1 < end {
                if tags[i] == key {
                    let v = Int(tags[i + 1])
                    return v < values.count ? values[v] : .none
                }
                i += 2
            }
            return .none
        }

        @inline(__always) func value(_ f: Feature, _ key: String) -> MapValue { value(f, keys[key]) }
    }

    let layers: [String: Layer]

    /// - Parameters:
    ///   - names: the layers that are read; nil: all
    ///   - points: whether single points are read too, each a line of one
    init(_ data: Data, names: Set<String>? = nil, points: Bool = false) throws {
        layers = try data.withUnsafeBytes { all in
            var out: [String: Layer] = [:]
            guard let base = all.baseAddress?.assumingMemoryBound(to: UInt8.self), all.count > 0 else { return out }
            var r = Reader(p: base, end: base + all.count)
            while let (field, kind) = try r.tag() {
                guard field == 3, kind == 2 else { try r.skip(kind); continue }
                let (lp, lend) = try r.bytes()
                if let l = try Self.layer(lp, lend, names, points) { out[l.name] = l }
            }
            return out
        }
    }

    /// The same tile with only some of its layers — scans only layer names without decoding geometry or features.
    static func only(_ names: Set<String>, of data: Data) throws -> Data {
        try data.withUnsafeBytes { all in
            guard let base = all.baseAddress?.assumingMemoryBound(to: UInt8.self), all.count > 0 else { return Data() }
            var out = Data()
            out.reserveCapacity(all.count)
            var r = Reader(p: base, end: base + all.count)
            while let (field, kind) = try r.tag() {
                guard field == 3, kind == 2 else { try r.skip(kind); continue }
                let (lp, lend) = try r.bytes()
                guard try layerNameIn(lp, lend, names) else { continue }
                out.append(26)
                var n = lend - lp
                while n > 127 { out.append(UInt8((n & 127) | 128)); n >>= 7 }
                out.append(UInt8(n))
                out.append(lp, count: lend - lp)
            }
            return out
        }
    }

    /// Reads field 1 (`name`) of a layer message (honoring protobuf last-value-wins while validating layer framing).
    private static func layerNameIn(_ lp: UnsafePointer<UInt8>, _ lend: UnsafePointer<UInt8>, _ names: Set<String>) throws -> Bool {
        var r = Reader(p: lp, end: lend)
        var lastName: (UnsafePointer<UInt8>, UnsafePointer<UInt8>)?
        while let (field, kind) = try r.tag() {
            if field == 1 && kind == 2 {
                lastName = try r.bytes()
            } else {
                try r.skip(kind)
            }
        }
        guard let (sp, send) = lastName else { return names.contains("") }
        let name = String(decoding: UnsafeBufferPointer(start: sp, count: send - sp), as: UTF8.self)
        return names.contains(name)
    }

    private static func layer(_ lp: UnsafePointer<UInt8>, _ lend: UnsafePointer<UInt8>, _ names: Set<String>?, _ points: Bool) throws -> Layer? {
        if let names {
            guard try layerNameIn(lp, lend, names) else { return nil }
        }
        var l = Layer()
        let byteLen = lend - lp
        l.points.reserveCapacity(byteLen / 4)
        l.tags.reserveCapacity(byteLen / 8)
        var r = Reader(p: lp, end: lend)
        var keyIdx: UInt32 = 0
        while let (field, kind) = try r.tag() {
            switch (field, kind) {
            case (1, 2):
                let (sp, send) = try r.bytes()
                l.name = String(decoding: UnsafeBufferPointer(start: sp, count: send - sp), as: UTF8.self)
            case (2, 2):
                let (fp, fend) = try r.bytes()
                try feature(fp, fend, &l, points)
            case (3, 2):
                let (sp, send) = try r.bytes()
                l.keys[String(decoding: UnsafeBufferPointer(start: sp, count: send - sp), as: UTF8.self)] = keyIdx
                keyIdx &+= 1
            case (4, 2):
                let (vp, vend) = try r.bytes()
                l.values.append(try value(vp, vend))
            case (5, 0):
                l.extent = max(1, Int(truncatingIfNeeded: try r.number()))
            default:
                try r.skip(kind)
            }
        }
        return l
    }

    private static func value(_ vp: UnsafePointer<UInt8>, _ vend: UnsafePointer<UInt8>) throws -> MapValue {
        var r = Reader(p: vp, end: vend), out = MapValue.none
        while let (field, kind) = try r.tag() {
            switch (field, kind) {
            case (1, 2):
                let (sp, send) = try r.bytes()
                out = .text(String(decoding: UnsafeBufferPointer(start: sp, count: send - sp), as: UTF8.self))
            case (2, 5):
                out = .number(Double(Float(bitPattern: try r.fixed32())))
            case (3, 1):
                out = .number(Double(bitPattern: try r.fixed64()))
            case (4, 0):
                out = .number(Double(Int64(bitPattern: try r.number())))
            case (5, 0):
                out = .number(Double(try r.number()))
            case (6, 0):
                let v = try r.number()
                out = .number(Double(Int64(bitPattern: v >> 1) ^ -Int64(bitPattern: v & 1)))
            case (7, 0):
                out = .flag(try r.number() != 0)
            default:
                try r.skip(kind)
            }
        }
        return out
    }

    private static func feature(_ fp: UnsafePointer<UInt8>, _ fend: UnsafePointer<UInt8>, _ l: inout Layer, _ points: Bool) throws {
        var r = Reader(p: fp, end: fend)
        var kindRaw: UInt64 = 0
        var firstTagP: UnsafePointer<UInt8>?, firstTagEnd: UnsafePointer<UInt8>?
        var extraTags: [(UnsafePointer<UInt8>, UnsafePointer<UInt8>)] = []
        var shapeP: UnsafePointer<UInt8>?, shapeEnd: UnsafePointer<UInt8>?
        while let (field, wire) = try r.tag() {
            switch (field, wire) {
            case (2, 2):
                let slice = try r.bytes()
                if firstTagP == nil { firstTagP = slice.0; firstTagEnd = slice.1 }
                else { extraTags.append(slice) }
            case (3, 0):
                kindRaw = try r.number()
            case (4, 2):
                let (sp, send) = try r.bytes()
                shapeP = sp; shapeEnd = send
            default:
                try r.skip(wire)
            }
        }
        guard let kind = Kind(rawValue: UInt8(truncatingIfNeeded: kindRaw)), kind != .point || points, let sp = shapeP, let send = shapeEnd else {
            return
        }
        let linesStart = l.lines.count
        let minPts = Int(kind.rawValue)
        var g = Reader(p: sp, end: send)
        var ax: Int32 = 0, ay: Int32 = 0
        var from = l.points.count
        var minX: Int32 = .max, minY: Int32 = .max, maxX: Int32 = .min, maxY: Int32 = .min
        while !g.isDone {
            let c = try g.number()
            let command = c & 7
            if command == 7 { continue }
            let rep = c >> 3
            // Each MoveTo/LineTo point requires at least 2 bytes (dx, dy), bounding both iterations and reserveCapacity.
            let maxPtsLeft = UInt64(max(0, send - g.p) >> 1)
            guard (command == 1 || command == 2), rep <= maxPtsLeft else { throw Failure.damaged }
            let n = Int(rep)
            var ok = true
            if command == 1 {
                for _ in 0..<n {
                    let dx = g.fastZigzag32(&ok), dy = g.fastZigzag32(&ok)
                    if !ok { throw Failure.damaged }
                    ax &+= dx; ay &+= dy
                    let cnt = l.points.count - from
                    if cnt >= minPts { l.lines.append(from..<l.points.count) }
                    from = l.points.count
                    l.points.append(SIMD2(ax, ay))
                    if ax < minX { minX = ax }; if ax > maxX { maxX = ax }
                    if ay < minY { minY = ay }; if ay > maxY { maxY = ay }
                }
            } else {
                l.points.reserveCapacity(l.points.count + n)
                for _ in 0..<n {
                    let dx = g.fastZigzag32(&ok), dy = g.fastZigzag32(&ok)
                    if !ok { throw Failure.damaged }
                    ax &+= dx; ay &+= dy
                    l.points.append(SIMD2(ax, ay))
                    if ax < minX { minX = ax }; if ax > maxX { maxX = ax }
                    if ay < minY { minY = ay }; if ay > maxY { maxY = ay }
                }
            }
        }
        if l.points.count - from >= minPts { l.lines.append(from..<l.points.count) }
        guard l.lines.count > linesStart else { return }

        let tagsStart = l.tags.count
        if let tp = firstTagP, let tend = firstTagEnd {
            var ok = true
            var t = Reader(p: tp, end: tend)
            while t.p < t.end {
                let v = t.fastUInt32(&ok)
                if !ok { throw Failure.damaged }
                l.tags.append(v)
            }
            for (ep, eend) in extraTags {
                var et = Reader(p: ep, end: eend)
                while et.p < et.end {
                    let v = et.fastUInt32(&ok)
                    if !ok { throw Failure.damaged }
                    l.tags.append(v)
                }
            }
        }
        l.features.append(Feature(kind: kind, tags: tagsStart..<l.tags.count, lines: linesStart..<l.lines.count, low: SIMD2(minX, minY), high: SIMD2(maxX, maxY)))
    }

    /// Raw-pointer protobuf reader with inline 1-byte / 2-byte varint fast paths.
    private struct Reader {
        var p: UnsafePointer<UInt8>
        let end: UnsafePointer<UInt8>

        @inline(__always) var isDone: Bool { p >= end }

        @inline(__always) mutating func number() throws -> UInt64 {
            guard p < end else { throw Failure.damaged }
            let b0 = p.pointee
            p += 1
            if b0 < 0x80 { return UInt64(b0) }
            guard p < end else { throw Failure.damaged }
            let b1 = p.pointee
            p += 1
            if b1 < 0x80 { return UInt64(b0 & 0x7f) | (UInt64(b1) << 7) }
            return try numberSlow(UInt64(b0 & 0x7f) | (UInt64(b1 & 0x7f) << 7))
        }

        private mutating func numberSlow(_ initial: UInt64) throws -> UInt64 {
            var out = initial, shift: UInt64 = 14
            while p < end, shift < 64 {
                let v = p.pointee
                p += 1
                out |= UInt64(v & 0x7f) << shift
                if v < 0x80 { return out }
                shift += 7
            }
            throw Failure.damaged
        }

        private mutating func fastNumberSlow(_ initial: UInt64, _ ok: inout Bool) -> UInt64 {
            var out = initial, shift: UInt64 = 14
            while p < end, shift < 64 {
                let v = p.pointee
                p += 1
                out |= UInt64(v & 0x7f) << shift
                if v < 0x80 { return out }
                shift += 7
            }
            ok = false
            return 0
        }

        @inline(__always) mutating func fastUInt32(_ ok: inout Bool) -> UInt32 {
            if p >= end { ok = false; return 0 }
            let b0 = p.pointee
            p += 1
            if b0 < 0x80 { return UInt32(b0) }
            if p >= end { ok = false; return 0 }
            let b1 = p.pointee
            p += 1
            if b1 < 0x80 { return UInt32(b0 & 0x7f) | (UInt32(b1) << 7) }
            return UInt32(truncatingIfNeeded: fastNumberSlow(UInt64(b0 & 0x7f) | (UInt64(b1 & 0x7f) << 7), &ok))
        }

        @inline(__always) mutating func fastZigzag32(_ ok: inout Bool) -> Int32 {
            let u = fastUInt32(&ok)
            return Int32(bitPattern: u >> 1) ^ -Int32(bitPattern: u & 1)
        }

        @inline(__always) mutating func tag() throws -> (field: UInt64, kind: UInt64)? {
            if p >= end { return nil }
            let v = try number()
            return (v >> 3, v & 7)
        }

        @inline(__always) mutating func bytes() throws -> (UnsafePointer<UInt8>, UnsafePointer<UInt8>) {
            let n = try number()
            guard n <= UInt64(end - p) else { throw Failure.damaged }
            let start = p
            p += Int(n)
            return (start, p)
        }

        @inline(__always) mutating func fixed32() throws -> UInt32 {
            guard end - p >= 4 else { throw Failure.damaged }
            let v = UInt32(littleEndian: UnsafeRawPointer(p).loadUnaligned(as: UInt32.self))
            p += 4
            return v
        }

        @inline(__always) mutating func fixed64() throws -> UInt64 {
            guard end - p >= 8 else { throw Failure.damaged }
            let v = UInt64(littleEndian: UnsafeRawPointer(p).loadUnaligned(as: UInt64.self))
            p += 8
            return v
        }

        @inline(__always) mutating func skip(_ kind: UInt64) throws {
            switch kind {
            case 0: _ = try number()
            case 1: guard end - p >= 8 else { throw Failure.damaged }; p += 8
            case 2: _ = try bytes()
            case 5: guard end - p >= 4 else { throw Failure.damaged }; p += 4
            default: throw Failure.damaged
            }
        }
    }
}
