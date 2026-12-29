import Foundation
import simd

/// One file of swisstopo's buildings (a "b3dm": a glTF with compressed meshes and a table of what is known of each building).
nonisolated struct BuildingFile {
    enum Failure: Error { case notAFile, noMesh, damaged }

    struct Mesh {
        var mesh: DracoMesh
        /// From the mesh's own measure to metres round `middle`.
        var transform: simd_double4x4
    }

    /// The middle of the file in the earth's own coordinates (ECEF), metres.
    let middle: SIMD3<Double>
    let meshes: [Mesh]
    /// What the table knows of the buildings, by their number.
    let table: Table
    #if DEBUG
        /// Unique Draco primitives decoded across the glTF scene graph (for time-free decode-once tests).
        let decodedPrimitiveCount: Int
    #endif

    struct Table {
        /// The highest point of the roof and the ground at the building, metres above the sea; nil where not known.
        var top: [Double?] = [], ground: [Double?] = []
        /// Its kind ("Gebaeude Einzelhaus") and its name in swisstopo's data.
        var kind: [String?] = [], name: [String?] = []
    }

    init(_ data: Data) throws {
        self = try data.withUnsafeBytes { try BuildingFile($0, isolateAllocations: false) }
    }

    #if DEBUG
        init(_ data: Data, isolateAllocations: Bool) throws {
            self = try data.withUnsafeBytes { try BuildingFile($0, isolateAllocations: isolateAllocations) }
        }
    #endif

    private init(_ b: UnsafeRawBufferPointer, isolateAllocations: Bool) throws {
        @inline(__always) func word(_ at: Int) throws -> Int {
            guard at >= 0, at + 4 <= b.count else { throw Failure.notAFile }
            return Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
        }
        @inline(__always) func part(_ at: Int, _ length: Int) throws -> UnsafeRawBufferPointer {
            guard at >= 0, length >= 0, at <= b.count, length <= b.count - at else { throw Failure.notAFile }
            return UnsafeRawBufferPointer(rebasing: b[at ..< (at + length)])
        }

        guard b.count >= 28, try word(0) == 0x6d64_3362 else { throw Failure.notAFile }
        let s0 = try word(12), s1 = try word(16), s2 = try word(20), s3 = try word(24)
        guard s0 >= 0, s1 >= 0, s2 >= 0, s3 >= 0 else { throw Failure.notAFile }
        let tableAt = 28 + s0 + s1
        let glb = tableAt + s2 + s3
        guard tableAt >= 28, glb >= tableAt, glb + 20 <= b.count else { throw Failure.notAFile }

        middle = try Self.parseFeatureTable(try part(28, s0))
        table = try Self.parseBatchTable(try part(tableAt, s2))

        guard try word(glb) == 0x4654_6c67 else { throw Failure.notAFile }
        let length = try word(glb + 12)
        let gltfBuf = try part(glb + 20, length)
        let binAt = glb + 20 + length
        let bin: UnsafeRawBufferPointer
        if binAt + 8 <= b.count, try word(binAt + 4) == 0x004e_4942 {
            bin = try part(binAt + 8, try word(binAt))
        } else {
            guard binAt + 8 <= b.count else { throw Failure.notAFile }
            bin = try part(0, 0)
        }

        let gltf = try Self.parseGLTF(gltfBuf)
        let nodes = gltf.nodes, shapes = gltf.meshes, views = gltf.bufferViews
        struct PrimitiveKey: Hashable { var bufferView: Int, position: Int, batch: Int? }
        var decoded: [PrimitiveKey: DracoMesh] = [:]
        var out: [Mesh] = []
        out.reserveCapacity(max(1, shapes.count))
        var visits = 0
        var totalCorners = 0

        func visit(_ i: Int, _ parent: simd_double4x4?, _ depth: Int) throws {
            // (nodes that name each other in a ring would be gone through for ever)
            visits += 1
            guard visits <= Self.maxVisits else { throw Failure.damaged }
            guard i >= 0 && i < nodes.count, depth < 16 else { return }
            let node = nodes[i]
            let m = parent.map { $0 * node.transform } ?? node.transform
            if let k = node.mesh, k >= 0 && k < shapes.count {
                for p in shapes[k] {
                    visits += 1
                    guard visits <= Self.maxVisits else { throw Failure.damaged }
                    guard p.mode == 4, p.bufferView >= 0 && p.bufferView < views.count else { continue }
                    let key = PrimitiveKey(bufferView: p.bufferView, position: p.position, batch: p.batch)
                    let draco: DracoMesh
                    if let cached = decoded[key] {
                        draco = cached
                    } else {
                        let v = views[p.bufferView]
                        guard v.byteOffset >= 0, v.byteLength >= 0, v.byteOffset <= bin.count,
                              v.byteLength <= bin.count - v.byteOffset else { throw Failure.notAFile }
                        let dracoBuf =
                            UnsafeRawBufferPointer(rebasing: bin[v.byteOffset ..< (v.byteOffset + v.byteLength)])
                        #if DEBUG
                            draco = try DracoMesh(
                                dracoBuf,
                                position: p.position,
                                batch: p.batch,
                                isolateAllocations: isolateAllocations
                            )
                        #else
                            draco = try DracoMesh(dracoBuf, position: p.position, batch: p.batch)
                        #endif
                        decoded[key] = draco
                    }
                    totalCorners += draco.corners.count
                    guard totalCorners <= DracoMesh.maxCorners else { throw Failure.damaged }
                    out.append(Mesh(mesh: draco, transform: m))
                }
            }
            for c in node.children { try visit(c, m, depth + 1) }
        }

        var hasRoot = false
        if gltf.scene >= 0 && gltf.scene < gltf.scenes.count, let sceneNodes = gltf.scenes[gltf.scene] {
            hasRoot = true
            for r in sceneNodes { try visit(r, nil, 0) }
        }
        if !hasRoot {
            var isChild = [Bool](repeating: false, count: nodes.count)
            for node in nodes {
                for c in node.children where c >= 0 && c < nodes.count { isChild[c] = true }
            }
            for r in 0 ..< nodes.count where !isChild[r] { try visit(r, nil, 0) }
        }
        guard !out.isEmpty else { throw Failure.noMesh }
        meshes = out
        #if DEBUG
            decodedPrimitiveCount = decoded.count
        #endif
    }

    // MARK: Fast bounds-checked UTF-8 JSON parsing (zero ObjC bridging)

    private struct GLTFPrimitive {
        var mode = 4
        var bufferView = -1
        var position = -1
        var batch: Int?
    }
    private struct GLTFNode {
        var transform = matrix_identity_double4x4
        var mesh: Int?
        var children: [Int] = []
    }
    private struct GLTFBufferView {
        var byteOffset = 0
        var byteLength = -1
    }
    private struct GLTFData {
        var scenes: [[Int]?] = []
        var scene = 0
        var nodes: [GLTFNode] = []
        var meshes: [[GLTFPrimitive]] = []
        var bufferViews: [GLTFBufferView] = []
    }

    private struct JSONCursor {
        let p: UnsafePointer<UInt8>
        let end: Int
        var at: Int

        init(_ buf: UnsafeRawBufferPointer) {
            var len = buf.count
            let base = buf.baseAddress?.assumingMemoryBound(to: UInt8.self) ?? UnsafePointer(bitPattern: 1)!
            while len > 0 && (base[len - 1] == 0 || base[len - 1] == 0x20) { len -= 1 }
            p = base
            end = len
            at = 0
        }

        var isEmpty: Bool { end == 0 }

        @inline(__always) mutating func skipWS() {
            while at < end {
                let c = p[at]
                if c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d { at += 1 } else { break }
            }
        }

        @inline(__always) mutating func expect(_ byte: UInt8) throws {
            skipWS()
            guard at < end, p[at] == byte else { throw Failure.notAFile }
            at += 1
        }

        @inline(__always) mutating func peek() -> UInt8? {
            skipWS()
            return at < end ? p[at] : nil
        }

        /// Reads a raw string token slice (between quotes) if it has no backslash escapes; otherwise falls back to decoded String.
        @inline(__always) mutating func scanStringRaw() throws -> (start: Int, len: Int, escaped: Bool) {
            skipWS()
            guard at < end, p[at] == 0x22 else { throw Failure.notAFile }
            at += 1
            let start = at
            var escaped = false
            while at < end {
                let c = p[at]
                if c == 0x22 {
                    let len = at - start
                    at += 1
                    return (start, len, escaped)
                }
                if c == 0x5c {
                    escaped = true
                    at += 2
                    guard at <= end else { throw Failure.notAFile }
                    continue
                }
                if c < 0x20 { throw Failure.notAFile }
                at += 1
            }
            throw Failure.notAFile
        }

        @inline(__always) func keyEquals(_ tok: (start: Int, len: Int, escaped: Bool),
                                         _ ascii: StaticString) throws -> Bool
        {
            if !tok.escaped {
                guard tok.len == ascii.utf8CodeUnitCount else { return false }
                let target = ascii.utf8Start
                let src = p + tok.start
                for i in 0 ..< tok.len where src[i] != target[i] { return false }
                return true
            }
            let decoded = try decodeEscapedString(tok.start, tok.len)
            return decoded == String(
                decoding: UnsafeBufferPointer(start: ascii.utf8Start, count: ascii.utf8CodeUnitCount),
                as: UTF8.self
            )
        }

        @inline(__always) private func rawEquals(_ tok: (start: Int, len: Int, escaped: Bool),
                                                 _ ascii: StaticString) -> Bool
        {
            guard !tok.escaped, tok.len == ascii.utf8CodeUnitCount else { return false }
            let target = ascii.utf8Start
            let src = p + tok.start
            for i in 0 ..< tok.len where src[i] != target[i] { return false }
            return true
        }

        private func decodeEscapedString(_ start: Int, _ len: Int) throws -> String {
            var bytes: [UInt8] = []
            bytes.reserveCapacity(len)
            var i = start
            let lim = start + len
            while i < lim {
                let c = p[i]
                if c != 0x5c { bytes.append(c); i += 1; continue }
                i += 1
                guard i < lim else { throw Failure.notAFile }
                let esc = p[i]; i += 1
                switch esc {
                case 0x22, 0x5c, 0x2f: bytes.append(esc)
                case 0x62: bytes.append(0x08)
                case 0x66: bytes.append(0x0c)
                case 0x6e: bytes.append(0x0a)
                case 0x72: bytes.append(0x0d)
                case 0x74: bytes.append(0x09)
                case 0x75:
                    guard i + 4 <= lim, let u = parseHex4(i) else { throw Failure.notAFile }
                    i += 4
                    var scalar: UInt32 = u
                    if (0xd800 ... 0xdbff).contains(u), i + 6 <= lim, p[i] == 0x5c, p[i + 1] == 0x75,
                       let low = parseHex4(i + 2), (0xdc00 ... 0xdfff).contains(low)
                    {
                        i += 6
                        scalar = 0x10000 + ((u - 0xd800) << 10) + (low - 0xdc00)
                    }
                    if let s = UnicodeScalar(scalar) {
                        for b in String(s).utf8 { bytes.append(b) }
                    }
                default: throw Failure.notAFile
                }
            }
            return String(decoding: bytes, as: UTF8.self)
        }

        private func parseHex4(_ i: Int) -> UInt32? {
            var v: UInt32 = 0
            for k in 0 ..< 4 {
                let c = p[i + k]
                let d: UInt32
                if c >= 0x30 && c <= 0x39 { d = UInt32(c - 0x30) }
                else if c >= 0x41 && c <= 0x46 { d = UInt32(c - 0x41 + 10) }
                else if c >= 0x61 && c <= 0x66 { d = UInt32(c - 0x61 + 10) }
                else { return nil }
                v = (v << 4) | d
            }
            return v
        }

        private static let pow10Table: [Double] = [
            1e0, 1e1, 1e2, 1e3, 1e4, 1e5, 1e6, 1e7, 1e8, 1e9, 1e10, 1e11, 1e12, 1e13, 1e14, 1e15,
        ]

        /// Exact-rounding fast ASCII Double parser: single IEEE-754 op when total digits ≤ 15 (0 ULP vs `Double(String)`),
        /// falling back to `Double(String)` for > 15 digits, scientific notation, or edge forms.
        @inline(__always) static func parseASCIIFloat(_ ptr: UnsafePointer<UInt8>, _ len: Int) -> Double? {
            guard len > 0 else { return nil }
            var i = 0
            var neg = false
            if ptr[0] == 0x2d { neg = true; i = 1 } else if ptr[0] == 0x2b { i = 1 }
            guard i < len else { return nil }
            var mantissa: UInt64 = 0
            var totalDigits = 0
            var intDigits = 0
            var fracDigits = 0
            var simple = true
            while i < len {
                let c = ptr[i]
                if c >= 0x30 && c <= 0x39 {
                    if totalDigits < 15 {
                        mantissa = mantissa &* 10 &+ UInt64(c - 0x30)
                        totalDigits += 1
                        intDigits += 1
                    } else { simple = false; break }
                    i += 1
                } else { break }
            }
            if simple && i < len && ptr[i] == 0x2e {
                i += 1
                while i < len {
                    let c = ptr[i]
                    if c >= 0x30 && c <= 0x39 {
                        if totalDigits < 15 {
                            mantissa = mantissa &* 10 &+ UInt64(c - 0x30)
                            totalDigits += 1
                            fracDigits += 1
                        } else { simple = false; break }
                        i += 1
                    } else { break }
                }
            }
            if simple && i == len && totalDigits > 0 && (intDigits > 0 || fracDigits > 0) {
                let v = fracDigits == 0 ? Double(mantissa) : Double(mantissa) / pow10Table[fracDigits]
                return neg ? -v : v
            }
            let str = String(decoding: UnsafeBufferPointer(start: ptr, count: len), as: UTF8.self)
            guard let v = Double(str), v.isFinite else { return nil }
            return v
        }

        mutating func readNumberToken() throws -> (start: Int, len: Int) {
            skipWS()
            let start = at
            guard at < end else { throw Failure.notAFile }
            if p[at] == 0x2d { at += 1 }
            guard at < end, p[at] >= 0x30 && p[at] <= 0x39 else { throw Failure.notAFile }
            while at < end && p[at] >= 0x30 && p[at] <= 0x39 { at += 1 }
            if at < end && p[at] == 0x2e {
                at += 1
                guard at < end, p[at] >= 0x30 && p[at] <= 0x39 else { throw Failure.notAFile }
                while at < end && p[at] >= 0x30 && p[at] <= 0x39 { at += 1 }
            }
            if at < end && (p[at] == 0x65 || p[at] == 0x45) {
                at += 1
                if at < end && (p[at] == 0x2b || p[at] == 0x2d) { at += 1 }
                guard at < end, p[at] >= 0x30 && p[at] <= 0x39 else { throw Failure.notAFile }
                while at < end && p[at] >= 0x30 && p[at] <= 0x39 { at += 1 }
            }
            return (start, at - start)
        }

        mutating func readDouble() throws -> Double {
            let tok = try readNumberToken()
            guard let v = Self.parseASCIIFloat(p + tok.start, tok.len) else { throw Failure.notAFile }
            return v
        }

        mutating func readInt() throws -> Int {
            skipWS()
            guard at < end else { throw Failure.notAFile }
            let start = at
            var neg = false
            if p[at] == 0x2d { neg = true; at += 1 }
            guard at < end, p[at] >= 0x30 && p[at] <= 0x39 else { throw Failure.notAFile }
            var val: Int64 = 0
            var overflow = false
            while at < end && p[at] >= 0x30 && p[at] <= 0x39 {
                let d = Int64(p[at] - 0x30)
                if val > (Int64.max - d) / 10 { overflow = true } else { val = val * 10 + d }
                at += 1
            }
            // If fractional/exponent follows, parse as Double and truncate
            if at < end && (p[at] == 0x2e || p[at] == 0x65 || p[at] == 0x45) {
                at = start
                let d = try readDouble()
                guard d.isFinite, let exact = Int(exactly: d.rounded(.towardZero)) else { throw Failure.notAFile }
                return exact
            }
            guard !overflow else { throw Failure.notAFile }
            return Int(neg ? -val : val)
        }

        mutating func skipValue(depth: Int = 0) throws {
            guard depth < 64 else { throw Failure.notAFile }
            skipWS()
            guard at < end else { throw Failure.notAFile }
            switch p[at] {
            case 0x22: // string
                _ = try scanStringRaw()
            case 0x7b: // object
                at += 1
                skipWS()
                if at < end && p[at] == 0x7d { at += 1; return }
                while true {
                    _ = try scanStringRaw()
                    try expect(0x3a)
                    try skipValue(depth: depth + 1)
                    skipWS()
                    guard at < end else { throw Failure.notAFile }
                    if p[at] == 0x2c { at += 1 } else if p[at] == 0x7d { at += 1; return }
                    else { throw Failure.notAFile }
                }
            case 0x5b: // array
                at += 1
                skipWS()
                if at < end && p[at] == 0x5d { at += 1; return }
                while true {
                    try skipValue(depth: depth + 1)
                    skipWS()
                    guard at < end else { throw Failure.notAFile }
                    if p[at] == 0x2c { at += 1 } else if p[at] == 0x5d { at += 1; return }
                    else { throw Failure.notAFile }
                }
            case 0x74: // true
                guard at + 4 <= end, p[at + 1] == 0x72, p[at + 2] == 0x75,
                      p[at + 3] == 0x65 else { throw Failure.notAFile }
                at += 4
            case 0x66: // false
                guard at + 5 <= end, p[at + 1] == 0x61, p[at + 2] == 0x6c, p[at + 3] == 0x73,
                      p[at + 4] == 0x65 else { throw Failure.notAFile }
                at += 5
            case 0x6e: // null
                guard at + 4 <= end, p[at + 1] == 0x75, p[at + 2] == 0x6c,
                      p[at + 3] == 0x6c else { throw Failure.notAFile }
                at += 4
            case 0x2d, 0x30 ... 0x39:
                _ = try readNumberToken()
            default:
                throw Failure.notAFile
            }
        }

        mutating func readObject(_ body: (inout JSONCursor, (start: Int, len: Int, escaped: Bool)) throws
            -> Void) throws
        {
            try expect(0x7b)
            skipWS()
            if at < end && p[at] == 0x7d { at += 1; return }
            while true {
                let key = try scanStringRaw()
                try expect(0x3a)
                try body(&self, key)
                skipWS()
                guard at < end else { throw Failure.notAFile }
                if p[at] == 0x2c { at += 1 } else if p[at] == 0x7d { at += 1; return } else { throw Failure.notAFile }
            }
        }

        mutating func readArray(_ body: (inout JSONCursor) throws -> Void) throws {
            try expect(0x5b)
            skipWS()
            if at < end && p[at] == 0x5d { at += 1; return }
            while true {
                try body(&self)
                skipWS()
                guard at < end else { throw Failure.notAFile }
                if p[at] == 0x2c { at += 1 } else if p[at] == 0x5d { at += 1; return } else { throw Failure.notAFile }
            }
        }

        mutating func readDoubleArray(maxCount: Int) throws -> [Double]? {
            guard peek() == 0x5b else { try skipValue(); return nil }
            var out: [Double] = []
            var seen = 0
            try readArray { c in
                seen += 1
                guard seen <= maxCount else { throw Failure.damaged }
                if let ch = c.peek(), ch == 0x2d || (ch >= 0x30 && ch <= 0x39) {
                    out.append(try c.readDouble())
                } else {
                    try c.skipValue()
                }
            }
            return out
        }

        mutating func readIntArray(maxCount: Int) throws -> [Int]? {
            guard peek() == 0x5b else { try skipValue(); return nil }
            var out: [Int] = []
            var seen = 0
            try readArray { c in
                seen += 1
                guard seen <= maxCount else { throw Failure.damaged }
                if let ch = c.peek(), ch == 0x2d || (ch >= 0x30 && ch <= 0x39) {
                    out.append(try c.readInt())
                } else {
                    try c.skipValue()
                }
            }
            return out
        }

        mutating func readMetresColumn(maxCount: Int) throws -> [Double?] {
            guard peek() == 0x5b else { try skipValue(); return [] }
            var out: [Double?] = []
            try readArray { c in
                guard out.count < maxCount else { throw Failure.damaged }
                guard let ch = c.peek() else { throw Failure.notAFile }
                var val: Double?
                if ch == 0x2d || (ch >= 0x30 && ch <= 0x39) {
                    val = try c.readDouble()
                } else if ch == 0x22 {
                    let tok = try c.scanStringRaw()
                    if !tok.escaped { val = Self.parseASCIIFloat(c.p + tok.start, tok.len) }
                    else { val = Double(try c.decodeEscapedString(tok.start, tok.len)) }
                } else {
                    try c.skipValue()
                }
                if let v = val, v > 0 && v < 10_000 { out.append(v) } else { out.append(nil) }
            }
            return out
        }

        private static let singleHouse = "Gebaeude Einzelhaus"

        mutating func readStringColumn(internSingleHouse: Bool = false, maxCount: Int) throws -> [String?] {
            guard peek() == 0x5b else { try skipValue(); return [] }
            var out: [String?] = []
            try readArray { c in
                guard out.count < maxCount else { throw Failure.damaged }
                guard c.peek() == 0x22 else { try c.skipValue(); out.append(nil); return }
                let tok = try c.scanStringRaw()
                if tok.escaped {
                    out.append(try c.decodeEscapedString(tok.start, tok.len))
                } else if internSingleHouse && c.rawEquals(tok, "Gebaeude Einzelhaus") {
                    out.append(Self.singleHouse)
                } else {
                    out.append(String(
                        decoding: UnsafeBufferPointer(start: c.p + tok.start, count: tok.len),
                        as: UTF8.self
                    ))
                }
            }
            return out
        }
    }

    private static func parseFeatureTable(_ buf: UnsafeRawBufferPointer) throws -> SIMD3<Double> {
        var c = JSONCursor(buf)
        if c.isEmpty { return .zero }
        var rtc: [Double]?
        try c.readObject { cur, key in
            if try cur.keyEquals(key, "RTC_CENTER") {
                rtc = try cur.readDoubleArray(maxCount: 3)
            } else {
                try cur.skipValue()
            }
        }
        let v = rtc ?? [0, 0, 0]
        guard v.count == 3,
              v.allSatisfy({ $0.isFinite && abs($0) <= Self.maxTransformValue }) else { throw Failure.notAFile }
        return SIMD3(v[0], v[1], v[2])
    }

    private static func parseBatchTable(_ buf: UnsafeRawBufferPointer) throws -> Table {
        var c = JSONCursor(buf)
        var t = Table()
        if c.isEmpty { return t }
        try c.readObject { cur, key in
            if try cur.keyEquals(key, "DACH_MAX") {
                t.top = try cur.readMetresColumn(maxCount: Self.most)
            } else if try cur.keyEquals(key, "GELAENDEPUNKT") {
                t.ground = try cur.readMetresColumn(maxCount: Self.most)
            } else if try cur.keyEquals(key, "OBJEKTART") {
                t.kind = try cur.readStringColumn(internSingleHouse: true, maxCount: Self.most)
            } else if try cur.keyEquals(key, "gml:id") {
                t.name = try cur.readStringColumn(maxCount: Self.most)
            } else {
                try cur.skipValue()
            }
        }
        return t
    }

    /// Entries at most in each list of a file: two bytes of text can be one, and in memory it is up to a hundred times as large. (Real tiles have two or three.)
    private static let most = 65_536
    /// At most 4,096 node/primitive visits or child-index entries per scene or node.
    private static let maxVisits = 4096
    /// Largest magnitude allowed in a glTF node transform or `RTC_CENTER` (Earth radius in ECEF is ~6.4e6 m).
    private static let maxTransformValue = 1e9

    private static func parseGLTF(_ buf: UnsafeRawBufferPointer) throws -> GLTFData {
        var c = JSONCursor(buf)
        var out = GLTFData()
        guard !c.isEmpty else { return out }
        try c.readObject { cur, key in
            if try cur.keyEquals(key, "scene") {
                if let ch = cur.peek(), ch == 0x2d || (ch >= 0x30 && ch <= 0x39) { out.scene = try cur.readInt() }
                else { try cur.skipValue() }
            } else if try cur.keyEquals(key, "scenes") {
                if cur.peek() == 0x5b {
                    try cur.readArray { arr in
                        var sNodes: [Int]?
                        if arr.peek() == 0x7b {
                            try arr.readObject { o, k in
                                if try o
                                    .keyEquals(k, "nodes") { sNodes = try o.readIntArray(maxCount: Self.maxVisits) }
                                else { try o.skipValue() }
                            }
                        } else { try arr.skipValue() }
                        guard out.scenes.count < Self.most else { throw Failure.damaged }
                        out.scenes.append(sNodes)
                    }
                } else { try cur.skipValue() }
            } else if try cur.keyEquals(key, "bufferViews") {
                if cur.peek() == 0x5b {
                    try cur.readArray { arr in
                        var bv = GLTFBufferView()
                        if arr.peek() == 0x7b {
                            try arr.readObject { o, k in
                                if try o.keyEquals(k, "byteOffset"), let ch = o.peek(),
                                   ch == 0x2d || (ch >= 0x30 && ch <= 0x39)
                                {
                                    bv.byteOffset = try o.readInt()
                                } else if try o.keyEquals(k, "byteLength"), let ch = o.peek(),
                                          ch == 0x2d || (ch >= 0x30 && ch <= 0x39)
                                {
                                    bv.byteLength = try o.readInt()
                                } else { try o.skipValue() }
                            }
                        } else { try arr.skipValue() }
                        guard out.bufferViews.count < Self.most else { throw Failure.damaged }
                        out.bufferViews.append(bv)
                    }
                } else { try cur.skipValue() }
            } else if try cur.keyEquals(key, "nodes") {
                if cur.peek() == 0x5b {
                    try cur.readArray { arr in
                        var node = GLTFNode()
                        var mat: [Double]?, tr: [Double]?, rot: [Double]?, sc: [Double]?
                        if arr.peek() == 0x7b {
                            try arr.readObject { o, k in
                                if try o.keyEquals(k, "matrix") { mat = try o.readDoubleArray(maxCount: 16) }
                                else if try o.keyEquals(k, "translation") { tr = try o.readDoubleArray(maxCount: 3) }
                                else if try o.keyEquals(k, "rotation") { rot = try o.readDoubleArray(maxCount: 4) }
                                else if try o.keyEquals(k, "scale") { sc = try o.readDoubleArray(maxCount: 3) }
                                else if try o.keyEquals(k, "mesh"), let ch = o.peek(),
                                        ch == 0x2d || (ch >= 0x30 && ch <= 0x39) { node.mesh = try o.readInt() }
                                else if try o
                                    .keyEquals(k, "children")
                                {
                                    node.children = try o.readIntArray(maxCount: Self.maxVisits) ?? []
                                } else { try o.skipValue() }
                            }
                        } else { try arr.skipValue() }
                        func valid(_ a: [Double], count: Int) -> Bool {
                            a.count == count && a.allSatisfy { $0.isFinite && abs($0) <= Self.maxTransformValue }
                        }
                        if let m = mat {
                            guard valid(m, count: 16) else { throw Failure.damaged }
                            node.transform = simd_double4x4(
                                SIMD4(m[0], m[1], m[2], m[3]),
                                SIMD4(m[4], m[5], m[6], m[7]),
                                SIMD4(m[8], m[9], m[10], m[11]),
                                SIMD4(m[12], m[13], m[14], m[15])
                            )
                        } else if tr != nil || rot != nil || sc != nil {
                            if let tr, !valid(tr, count: 3) { throw Failure.damaged }
                            if let rot {
                                guard valid(rot, count: 4),
                                      rot[0] * rot[0] + rot[1] * rot[1] + rot[2] * rot[2] + rot[3] * rot[3] > 1e-12
                                else { throw Failure.damaged }
                            }
                            if let sc, !valid(sc, count: 3) { throw Failure.damaged }
                            let t = tr ?? [0.0, 0.0, 0.0]
                            let q = rot ?? [0.0, 0.0, 0.0, 1.0]
                            let s = sc ?? [1.0, 1.0, 1.0]
                            let turn = simd_double3x3(simd_quatd(ix: q[0], iy: q[1], iz: q[2], r: q[3]))
                            let x = turn.columns.0 * s[0], y = turn.columns.1 * s[1], z = turn.columns.2 * s[2]
                            node.transform = simd_double4x4(
                                SIMD4(x.x, x.y, x.z, 0),
                                SIMD4(y.x, y.y, y.z, 0),
                                SIMD4(z.x, z.y, z.z, 0),
                                SIMD4(t[0], t[1], t[2], 1)
                            )
                        }
                        guard out.nodes.count < Self.most else { throw Failure.damaged }
                        out.nodes.append(node)
                    }
                } else { try cur.skipValue() }
            } else if try cur.keyEquals(key, "meshes") {
                if cur.peek() == 0x5b {
                    try cur.readArray { arr in
                        var prims: [GLTFPrimitive] = []
                        if arr.peek() == 0x7b {
                            try arr.readObject { o, k in
                                if try o.keyEquals(k, "primitives") && o.peek() == 0x5b {
                                    try o.readArray { pa in
                                        var pr = GLTFPrimitive()
                                        if pa.peek() == 0x7b {
                                            try pa.readObject { po, pk in
                                                if try po.keyEquals(pk, "mode"), let ch = po.peek(),
                                                   ch == 0x2d || (ch >= 0x30 && ch <= 0x39)
                                                {
                                                    pr.mode = try po.readInt()
                                                } else if try po.keyEquals(pk, "extensions") && po.peek() == 0x7b {
                                                    try po.readObject { eo, ek in
                                                        if try eo.keyEquals(ek, "KHR_draco_mesh_compression") && eo
                                                            .peek() == 0x7b
                                                        {
                                                            try eo.readObject { dro, drk in
                                                                if try dro.keyEquals(drk, "bufferView"),
                                                                   let ch = dro.peek(),
                                                                   ch == 0x2d || (ch >= 0x30 && ch <= 0x39)
                                                                {
                                                                    pr.bufferView = try dro.readInt()
                                                                } else if try dro.keyEquals(drk, "attributes") && dro
                                                                    .peek() == 0x7b
                                                                {
                                                                    try dro.readObject { ao, ak in
                                                                        if try ao.keyEquals(ak, "POSITION"),
                                                                           let ch = ao.peek(),
                                                                           ch == 0x2d || (ch >= 0x30 && ch <= 0x39)
                                                                        {
                                                                            pr.position = try ao.readInt()
                                                                        } else if try ao.keyEquals(ak, "_BATCHID"),
                                                                                  let ch = ao.peek(),
                                                                                  ch == 0x2d ||
                                                                                  (ch >= 0x30 && ch <= 0x39)
                                                                        {
                                                                            pr.batch = try ao.readInt()
                                                                        } else { try ao.skipValue() }
                                                                    }
                                                                } else { try dro.skipValue() }
                                                            }
                                                        } else { try eo.skipValue() }
                                                    }
                                                } else { try po.skipValue() }
                                            }
                                        } else { try pa.skipValue() }
                                        guard prims.count < Self.maxVisits else { throw Failure.damaged }
                                        if pr.position >= 0 && pr.bufferView >= 0 { prims.append(pr) }
                                    }
                                } else { try o.skipValue() }
                            }
                        } else { try arr.skipValue() }
                        guard out.meshes.count < Self.most else { throw Failure.damaged }
                        out.meshes.append(prims)
                    }
                } else { try cur.skipValue() }
            } else {
                try cur.skipValue()
            }
        }
        return out
    }
}
