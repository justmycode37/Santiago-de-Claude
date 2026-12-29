// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// Fuzz and bounds-safety tests for raw-pointer network decoders (Draco, BuildingFile/Mesh, and later pieces).
/// Every cut, seeded byte flip, and oversized header count/offset must throw or return nil — never read out of bounds or crash.
@Suite struct DecodeSafetyTests {
    private static let cell = BuildingCell(BuildingSets.built.sets[0], 1320, 1630)
    private static func b3dmFixture() throws -> Data {
        try Data(contentsOf: RepoFiles.root
            .appendingPathComponent("shared/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
    }

    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Extracts all embedded Draco buffers (with their glTF position/batch attribute IDs) from a real b3dm fixture.
    private static func extractDraco(_ b3dm: Data) throws -> [(data: Data, position: Int, batch: Int?)] {
        var out: [(Data, Int, Int?)] = []
        b3dm.withUnsafeBytes { b in
            func word(_ at: Int)
                -> Int
            {
                Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt32.self)))
            }
            guard b.count >= 28 else { return }
            let s0 = word(12), s1 = word(16), s2 = word(20), s3 = word(24)
            let glb = 28 + s0 + s1 + s2 + s3
            guard glb + 20 <= b.count else { return }
            let jLen = word(glb + 12)
            let jData = Data(b[(glb + 20) ..< (glb + 20 + jLen)])
            let binAt = glb + 20 + jLen
            guard binAt + 8 <= b.count else { return }
            let binLen = word(binAt)
            let binStart = binAt + 8
            guard let json = try? JSONSerialization.jsonObject(with: jData) as? [String: Any],
                  let views = json["bufferViews"] as? [[String: Any]],
                  let meshes = json["meshes"] as? [[String: Any]] else { return }
            for mesh in meshes {
                for p in mesh["primitives"] as? [[String: Any]] ?? [] {
                    guard let ext =
                        (p["extensions"] as? [String: Any])?["KHR_draco_mesh_compression"] as? [String: Any],
                        let bv = ext["bufferView"] as? Int, bv >= 0, bv < views.count,
                        let attrs = ext["attributes"] as? [String: Int],
                        let pos = attrs["POSITION"] else { continue }
                    let v = views[bv]
                    let off = v["byteOffset"] as? Int ?? 0
                    let len = v["byteLength"] as? Int ?? 0
                    guard off >= 0, len > 0, off + len <= binLen, binStart + off + len <= b.count else { continue }
                    let slice = Data(b[(binStart + off) ..< (binStart + off + len)])
                    out.append((slice, pos, attrs["_BATCHID"]))
                }
            }
        }
        #expect(!out.isEmpty)
        return out
    }

    private static func checkDraco(_ bytes: [UInt8], position: Int, batch: Int?) {
        let decoded = bytes.withUnsafeBytes { try? DracoMesh(
            $0,
            position: position,
            batch: batch,
            isolateAllocations: true
        ) }
        if let m = decoded {
            let vCount = m.positions.count / 3
            #expect(m.positions.count % 3 == 0 && vCount > 0)
            #expect(m.corners.count % 3 == 0)
            for c in m.corners { #expect(c >= 0 && Int(c) < vCount) }
            if !m.batches.isEmpty { #expect(m.batches.count == m.corners.count) }
        }
    }

    private static func checkBuilding(_ data: Data) {
        guard let file = try? BuildingFile(data, isolateAllocations: true),
              let mesh = try? BuildingMesh(file, origin: cell.middle) else { return }
        for p in mesh.parts {
            #expect(p.vertices.range.upperBound <= mesh.vertices.count)
            #expect(p.infos.range.upperBound <= mesh.infos.count)
            for s in [p.near, p.middle, p.far, p.block] {
                #expect(s.range.upperBound <= mesh.indices.count && s.count % 3 == 0)
            }
        }
        _ = try? mesh.blob()
    }

    @Test func dracoCutsFlipsAndHugeHeaderCounts() throws {
        let b3dm = try Self.b3dmFixture()
        let buffers = try Self.extractDraco(b3dm)
        var rng = SplitMix(state: 0xD1AC_05AF_E711_0001)

        for (raw, pos, batch) in buffers {
            let good = [UInt8](raw)
            // Sanity: real buffer decodes cleanly.
            let ok = try good
                .withUnsafeBytes { try DracoMesh($0, position: pos, batch: batch, isolateAllocations: true) }
            #expect(!ok.positions.isEmpty && !ok.corners.isEmpty)

            // 1. Cut at every header length, strided interior lengths, and every tail length.
            let headEnd = min(good.count, 256)
            for n in 0 ..< headEnd { Self.checkDraco(Array(good.prefix(n)), position: pos, batch: batch) }
            for n in stride(from: headEnd, to: max(headEnd, good.count - 64), by: 19) {
                Self.checkDraco(Array(good.prefix(n)), position: pos, batch: batch)
            }
            for n in max(0, good.count - 64) ..< good.count {
                Self.checkDraco(Array(good.prefix(n)), position: pos, batch: batch)
            }

            // 2. Seeded single- and multi-byte flips across the Draco bitstream.
            for _ in 0 ..< 400 {
                var bad = good
                let flips = Int.random(in: 1 ... 8, using: &rng)
                for _ in 0 ..< flips {
                    let at = Int.random(in: 0 ..< bad.count, using: &rng)
                    bad[at] ^= UInt8.random(in: 1 ... 255, using: &rng)
                }
                if Bool.random(using: &rng) {
                    let cut = Int.random(in: 1 ..< bad.count, using: &rng)
                    bad.removeLast(cut)
                }
                Self.checkDraco(bad, position: pos, batch: batch)
            }

            // 3. Oversized varint counts and offsets injected into Draco header/connectivity/attribute fields.
            let hugeVarints: [[UInt8]] = [
                [0xff, 0xff, 0xff, 0xff, 0x0f], // UInt32.max
                [0xff, 0xff, 0xff, 0xff, 0x7f], // > 32 bits
                [0xff, 0xff, 0xff, 0xff, 0xff, 0x01], // unterminated > 35 bits
                [0x80, 0x80, 0x80, 0x80, 0x08], // 0x8000_0000
                [0xfe, 0xff, 0x3f], // ~1_048_574
                [0x00],
                [0xff],
            ]
            for off in 11 ..< min(good.count, 96) {
                for hv in hugeVarints where off + hv.count <= good.count {
                    var bad = good
                    for k in 0 ..< hv.count { bad[off + k] = hv[k] }
                    Self.checkDraco(bad, position: pos, batch: batch)
                }
            }

            // 4. Random garbage and valid-magic random payloads.
            let dracoMagic: [UInt8] = [0x44, 0x52, 0x41, 0x43, 0x4f, 2, 2, 1, 1, 0, 0]
            for i in 0 ..< 100 {
                let len = Int.random(in: 0 ... 256, using: &rng)
                var garbage = [UInt8](repeating: 0, count: len)
                for j in 0 ..< len { garbage[j] = UInt8.random(in: 0 ... 255, using: &rng) }
                if i % 2 == 0, len >= dracoMagic.count {
                    for j in 0 ..< dracoMagic.count { garbage[j] = dracoMagic[j] }
                }
                Self.checkDraco(garbage, position: pos, batch: batch)
            }
        }
    }

    @Test func buildingFileAndMeshCutsFlipsAndHugeHeaders() throws {
        let raw = try Self.b3dmFixture()
        let good = [UInt8](raw)
        var rng = SplitMix(state: 0xB3D3_5AF3_7E57_0002)

        // 1. Truncations across b3dm header, JSON tables, GLB header, and tail.
        let headEnd = min(good.count, 160)
        for n in 0 ..< headEnd { Self.checkBuilding(Data(good.prefix(n))) }
        for n in stride(from: headEnd, to: max(headEnd, good.count - 64), by: 73) {
            Self.checkBuilding(Data(good.prefix(n)))
        }
        for n in max(0, good.count - 64) ..< good.count {
            Self.checkBuilding(Data(good.prefix(n)))
        }

        // 2. Huge counts and offsets in b3dm header (byteLength, s0, s1, s2, s3) and GLB chunk headers.
        let hugeWords: [UInt32] = [0, 1, 0x0010_0000, 0x7fff_ffff, 0x8000_0000, 0xffff_fff0, 0xffff_ffff]
        let s0 =
            Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) }))
        let s1 =
            Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self) }))
        let s2 =
            Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self) }))
        let s3 =
            Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self) }))
        let glbAt = 28 + s0 + s1 + s2 + s3
        let jLen = Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(
            fromByteOffset: glbAt + 12,
            as: UInt32.self
        ) }))
        let binAt = glbAt + 20 + jLen
        let headerOffsets = [8, 12, 16, 20, 24, glbAt + 8, glbAt + 12, binAt]
        for off in headerOffsets where off + 4 <= good.count {
            for w in hugeWords {
                var bad = good
                withUnsafeBytes(of: w.littleEndian) { src in
                    for k in 0 ..< 4 { bad[off + k] = src[k] }
                }
                Self.checkBuilding(Data(bad))
            }
        }

        // 3. Seeded byte flips across the entire b3dm file.
        for _ in 0 ..< 300 {
            var bad = good
            let flips = Int.random(in: 1 ... 8, using: &rng)
            for _ in 0 ..< flips {
                let at = Int.random(in: 0 ..< bad.count, using: &rng)
                bad[at] ^= UInt8.random(in: 1 ... 255, using: &rng)
            }
            Self.checkBuilding(Data(bad))
        }

        // 4. Hostile JSON/glTF structures (huge bufferView offsets/lengths, integer overflows, malformed escapes).
        func wrapB3DM(
            ft: String = #"{"RTC_CENTER":[4300000,600000,4600000]}"#,
            bt: String = "{}",
            gltf: String,
            bin: [UInt8] = []
        ) -> Data {
            func pad4(_ s: String) -> [UInt8] {
                var b = [UInt8](s.utf8)
                while b.count % 4 != 0 { b.append(0x20) }
                return b
            }
            func words(_ v: [UInt32]) -> [UInt8] {
                var out: [UInt8] = []
                for n in v { withUnsafeBytes(of: n.littleEndian) { out.append(contentsOf: $0) } }
                return out
            }
            let ftB = pad4(ft), btB = pad4(bt), jB = pad4(gltf)
            var binB = bin
            while binB.count % 4 != 0 { binB.append(0) }
            let glbLen = UInt32(20 + jB.count + 8 + binB.count)
            let totalLen = UInt32(28 + ftB.count + btB.count) + glbLen
            var out: [UInt8] = []
            out.append(contentsOf: "b3dm".utf8)
            out.append(contentsOf: words([1, totalLen, UInt32(ftB.count), 0, UInt32(btB.count), 0]))
            out.append(contentsOf: ftB)
            out.append(contentsOf: btB)
            out.append(contentsOf: "glTF".utf8)
            out.append(contentsOf: words([2, glbLen, UInt32(jB.count), 0x4e4f_534a]))
            out.append(contentsOf: jB)
            out.append(contentsOf: words([UInt32(binB.count), 0x004e_4942]))
            out.append(contentsOf: binB)
            return Data(out)
        }

        let hostileGLTFs = [
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]}],"bufferViews":[{"byteOffset":2147483640,"byteLength":64}]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]}],"bufferViews":[{"byteOffset":9223372036854775800,"byteLength":32}]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]}],"bufferViews":[{"byteOffset":-10,"byteLength":10}]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":999999,"attributes":{"POSITION":-1}}}}]}],"bufferViews":[]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0,"matrix":[1e308,0,0,0,0,1e308,0,0,0,0,1e308,0,0,0,0,1]}],"meshes":[],"bufferViews":[]}"#,
            #"{"unterminated":"abc\"#,
            #"{"badUnicode":"\u12"}"#,
        ]
        for g in hostileGLTFs { Self.checkBuilding(wrapB3DM(
            gltf: g,
            bin: [0x44, 0x52, 0x41, 0x43, 0x4f, 2, 2, 1, 1, 0, 0, 0]
        )) }
        Self.checkBuilding(wrapB3DM(ft: #"{"RTC_CENTER":[1e300,1e300,1e300]}"#, gltf: "{}"))
        Self.checkBuilding(wrapB3DM(bt: #"{"gml:id":["\uD800\u12","#, gltf: "{}"))
    }

    // MARK: Regression tests for Piece 1 review findings

    private func varint(_ v: Int) -> [UInt8] {
        var n = UInt64(v), out: [UInt8] = []
        repeat { out.append(UInt8(n & 0x7f) | (n > 0x7f ? 0x80 : 0)); n >>= 7 } while n > 0
        return out
    }

    private func le32(_ v: UInt32) -> [UInt8] {
        withUnsafeBytes(of: v.littleEndian) { Array($0) }
    }

    private func leF32(_ v: Float) -> [UInt8] {
        le32(v.bitPattern)
    }

    /// Packs `walk=0` plain edgebreaker step codes (C=0: 1 bit `0`; S=1, L=3, R=5, E=7: 3 bits LSB-first).
    private func packPlainSteps(_ steps: [Int]) -> [UInt8] {
        var out: [UInt8] = [], bitPos = 0
        func put(_ val: Int, _ bits: Int) {
            for b in 0 ..< bits {
                let idx = bitPos >> 3
                if idx >= out.count { out.append(0) }
                if (val >> b) & 1 != 0 { out[idx] |= UInt8(1 << (bitPos & 7)) }
                bitPos += 1
            }
        }
        for s in steps {
            if s == 0 { put(0, 1) } else { put(s, 3) }
        }
        return out
    }

    /// Minimal valid rANS mode-1 symbol stream that decodes `0` forever (supports both 12-bit `lut32` and >12-bit `lut64`).
    private func ransZeroSymbols(length: Int) -> [UInt8] {
        let bits = min(20, max(12, 3 * length / 2))
        let whole = 1 << bits
        var out: [UInt8] = [1, UInt8(length)] // mode 1, bit-length
        out += varint(1) // n = 1 symbol (symbol 0)
        // Encode c = whole with kind=2 (22-bit freq: low 6 bits in v>>2, next 8 in b1, top 8 in b2)
        out.append(UInt8(((whole & 0x3f) << 2) | 2))
        out.append(UInt8((whole >> 6) & 0xff))
        out.append(UInt8((whole >> 14) & 0xff))
        out += varint(1) // encoded stream size = 1 byte
        out.append(0x00) // kind=0, v=0 => state = base; symbol 0 keeps state = base forever
        return out
    }

    /// Builds a valid `walk=0` Draco 2.2 bitstream for isolated testing of `walk=0`, `parted()`, `order(byDegree:false)`,
    /// `plainNumbers`, `lut64`, and `skipSymbols` mode 1.
    private func makeWalk0Draco(
        written: Int,
        faces: Int,
        steps: [Int],
        splits: Int = 0,
        startsZeroProb: UInt8 = 255,
        seams: Int = 0,
        seamZeroProb: UInt8 = 1,
        cornerParted: Bool = false,
        byDegree: Bool = false,
        prefixSkippedRansLen: Int? = nil,
        posCoding: UInt8 = 0,
        posType: UInt8 = 5,
        posPayload: [UInt8],
        posPostBytes: [UInt8] = []
    ) -> [UInt8] {
        var b: [UInt8] = [0x44, 0x52, 0x41, 0x43, 0x4f, 2, 2, 1, 1, 0, 0] // DRACO 2.2 mesh edgebreaker
        b.append(0) // walk = 0 (plain)
        b += varint(written)
        b += varint(faces)
        b.append(UInt8(seams))
        b += varint(steps.count)
        b += varint(splits)
        b += varint(0) // topology split jumps = 0
        let stepBytes = packPlainSteps(steps)
        b += varint(stepBytes.count)
        b += stepBytes
        b += encodeDracoFlags(Array(repeating: startsZeroProb < 128, count: max(1, faces)), zero: 128)
        for _ in 0 ..< seams {
            b += encodeDracoFlags(Array(repeating: seamZeroProb < 128, count: max(1, faces * 3)), zero: 128)
        }

        // Attributes: 1 decoder
        b.append(1) // decoders
        b.append(UInt8(bitPattern: Int8(cornerParted ? 0 : -1))) // seam index
        b.append(cornerParted ? 1 : 0) // corner-parted
        b.append(byDegree ? 1 : 0) // traversal order

        let attrCount = prefixSkippedRansLen == nil ? 1 : 2
        b += varint(attrCount)
        if prefixSkippedRansLen != nil {
            // Unneeded attribute (id = 99) before POSITION to exercise skipSymbols mode 1
            b += [1, 5, 1, 0] + varint(99)
        }
        // POSITION attribute (id = 0, parts = 3)
        b += [0, posType, 3, 0] + varint(0)
        if prefixSkippedRansLen != nil { b.append(1) } // coding = 1 (integer) for skipped attr
        b.append(posCoding)

        if let skipLen = prefixSkippedRansLen {
            b.append(UInt8(bitPattern: Int8(-2))) // method = -2 (none)
            b.append(1) // compressed = 1
            b += ransZeroSymbols(length: skipLen)
        }
        b += posPayload
        b += posPostBytes
        return b
    }

    private func wrapB3DM(
        ft: String = #"{"RTC_CENTER":[4300000,600000,4600000]}"#,
        bt: String = "{}",
        gltf: String,
        bin: [UInt8]
    ) -> Data {
        func pad4(_ s: String) -> [UInt8] {
            var b = [UInt8](s.utf8)
            while b.count % 4 != 0 { b.append(0x20) }
            return b
        }
        let ftB = pad4(ft), btB = pad4(bt), jB = pad4(gltf)
        var binB = bin
        while binB.count % 4 != 0 { binB.append(0) }
        let glbLen = UInt32(20 + jB.count + 8 + binB.count)
        let totalLen = UInt32(28 + ftB.count + btB.count) + glbLen
        var out: [UInt8] = []
        out.append(contentsOf: "b3dm".utf8)
        for w in [UInt32(1), totalLen, UInt32(ftB.count), 0, UInt32(btB.count), 0] { out += le32(w) }
        out += ftB; out += btB
        out.append(contentsOf: "glTF".utf8)
        for w in [UInt32(2), glbLen, UInt32(jB.count), 0x4e4f_534a] { out += le32(w) }
        out += jB
        for w in [UInt32(binB.count), 0x004e_4942] { out += le32(w) }
        out += binB
        return Data(out)
    }

    /// Findings 1, 4, 7a: isolated-allocation ASan tests for `walk=0`, `parted()`, `order(byDegree:false)`,
    /// `plainNumbers`, `lut64`, and `skipSymbols` mode 1 (plus crafted `parted()` overflow attempts).
    @Test func dracoWalk0PartedOrderPlainLut64AndSkipSymbols() throws {
        // 1. Valid walk=0 + order(byDegree: false) + plainNumbers (Int32) + skipSymbols mode 1 (red without Finding 7 fix!).
        let tri1Coords: [Int32] = [0, 0, 0, 10, 0, 0, 0, 10, 0]
        let tri1Raw = tri1Coords.flatMap { le32(UInt32(bitPattern: $0)) }
        let skippedMode1 = makeWalk0Draco(
            written: 3, faces: 1, steps: [7],
            byDegree: false, prefixSkippedRansLen: 12,
            posCoding: 0, posType: 5, posPayload: tri1Raw
        )
        let mSkip = try skippedMode1.withUnsafeBytes { try DracoMesh(
            $0,
            position: 0,
            batch: nil,
            isolateAllocations: true
        ) }
        #expect(mSkip.positions.count == 9 && mSkip.corners.count == 3)

        // 2. Valid walk=0 + seam-parted (`parted()`) + order(byDegree: false) on 2-face strip (E, R) with all seam edges split.
        // Without seam split: 4 vertices; with seam split across shared edge: 6 parted vertices (cornerCount = 6).
        let sixPts = (0 ..< 18).flatMap { le32(UInt32($0)) }
        let partedMesh = makeWalk0Draco(
            written: 4, faces: 2, steps: [7, 5],
            seams: 1, seamZeroProb: 1, cornerParted: true, byDegree: false,
            posCoding: 0, posType: 5, posPayload: sixPts
        )
        let mParted = try partedMesh.withUnsafeBytes { try DracoMesh(
            $0,
            position: 0,
            batch: nil,
            isolateAllocations: true
        ) }
        #expect(mParted.corners.count == 6 && mParted.positions.count >= 12)

        // 3. Valid lut64 (length = 10 => bits = 15 => 32768-entry UInt64 LUT) on POSITION attribute.
        let lut64Payload: [UInt8] = [UInt8(bitPattern: Int8(-2)), 1] + ransZeroSymbols(length: 10)
        let lut64Post: [UInt8] = leF32(1.0) + leF32(2.0) + leF32(3.0) + leF32(10.0) + [10]
        let lut64Mesh = makeWalk0Draco(
            written: 3, faces: 1, steps: [7],
            byDegree: false, posCoding: 2, posType: 9,
            posPayload: lut64Payload, posPostBytes: lut64Post
        )
        let mLut64 = try lut64Mesh
            .withUnsafeBytes { try DracoMesh($0, position: 0, batch: nil, isolateAllocations: true) }
        #expect(mLut64.positions == [1, 2, 3, 1, 2, 3, 1, 2, 3])

        // 4. plainNumbers float type 9 including NaN and ±Inf (must never trap on Double/Float -> Int32).
        let weirdFloats: [UInt32] = [
            Float(1.5).bitPattern, Float.nan.bitPattern, Float.infinity.bitPattern,
            (-Float.infinity).bitPattern, Float(1e30).bitPattern, Float(-1e30).bitPattern,
            0, 0, 0,
        ]
        let plainFloatMesh = makeWalk0Draco(
            written: 3, faces: 1, steps: [7],
            byDegree: true, posCoding: 0, posType: 9,
            posPayload: weirdFloats.flatMap { le32($0) }
        )
        let mPlainF = try plainFloatMesh.withUnsafeBytes { try DracoMesh(
            $0,
            position: 0,
            batch: nil,
            isolateAllocations: true
        ) }
        #expect(mPlainF.positions.count == 9)

        // 5. Crafted walk=0 + seam-parted meshes exercising `Step.c`/`Step.s`/`Step.r`/`Step.l` and `parted()`
        //    paths (both wanted and unwanted decoders) under `isolateAllocations: true`.
        let craftedStepSeqs: [[Int]] = [
            [7, 5, 3, 0], // E, R, L, C
            [7, 5, 5, 0], // E, R, R, C
            [7, 7, 1, 5, 0], // E, E, S, R, C
            [7, 5, 7, 1, 0, 0], // E, R, E, S, C, C
            [7, 3, 3, 3, 0], // E, L, L, L, C
            [7, 5, 5, 5, 0, 5], // E, R, R, R, C, R
        ]
        for seq in craftedStepSeqs {
            for extraFaces in [0, 1] {
                for splits in [0, 1, 2] {
                    for byDeg in [false, true] {
                        let fCount = seq.count + extraFaces
                        // Test BOTH wanted (order) and unwanted (line 983 m.first[p] count loop) seam-parted decoders!
                        var crafted = makeWalk0Draco(
                            written: fCount * 3, faces: fCount, steps: seq,
                            splits: splits, startsZeroProb: extraFaces > 0 ? 1 : 255,
                            seams: 1, seamZeroProb: 1,
                            cornerParted: true, byDegree: byDeg,
                            posCoding: 0, posType: 5,
                            posPayload: [UInt8](repeating: 0, count: fCount * 3 * 12)
                        )
                        Self.checkDraco(crafted, position: 0, batch: nil)
                        Self.checkDraco(crafted, position: 99, batch: nil)
                        for i in 11 ..< min(crafted.count, 48) {
                            var bad = crafted
                            bad[i] ^= 0xff
                            Self.checkDraco(bad, position: 0, batch: nil)
                            Self.checkDraco(bad, position: 99, batch: nil)
                        }
                        crafted.removeLast(min(12, crafted.count))
                        Self.checkDraco(crafted, position: 0, batch: nil)
                    }
                }
            }
        }

        // 6. Cuts and seeded byte flips across all synthetic fixtures under isolateAllocations = true.
        var rng = SplitMix(state: 0xD1AC_0404_CAFE_BABE)
        for fixture in [skippedMode1, partedMesh, lut64Mesh, plainFloatMesh] {
            for n in 0 ..< fixture.count { Self.checkDraco(Array(fixture.prefix(n)), position: 0, batch: nil) }
            for _ in 0 ..< 200 {
                var bad = fixture
                for _ in 0 ..< Int.random(in: 1 ... 5, using: &rng) {
                    bad[Int.random(in: 0 ..< bad.count, using: &rng)] ^= UInt8.random(in: 1 ... 255, using: &rng)
                }
                Self.checkDraco(bad, position: 0, batch: nil)
            }
        }
    }

    /// Encodes a boolean flag sequence in Draco's binary rANS (`DracoFlags`) format.
    private func encodeDracoFlags(_ bits: [Bool], zero: Int = 128) -> [UInt8] {
        let one = 256 - zero
        var x = 4096
        var o: [UInt8] = []
        for b in bits.reversed() {
            let p = b ? one : zero
            while x >= 4096 * p { o.append(UInt8(x & 255)); x >>= 8 }
            x = ((x / p) << 8) + (x % p) + (b ? 0 : one)
        }
        let y = x - 4096
        if y < (1 << 6) {
            o.append(UInt8(y))
        } else if y < (1 << 14) {
            let v = UInt16(y | (1 << 14))
            o.append(UInt8(v & 0xff)); o.append(UInt8(v >> 8))
        } else {
            let v = UInt32(y | (2 << 22))
            o.append(UInt8(v & 0xff)); o.append(UInt8((v >> 8) & 0xff)); o.append(UInt8((v >> 16) & 0xff))
        }
        return [UInt8(zero)] + varint(o.count) + o
    }

    /// Targeted hostile Draco meshes run under `isolateAllocations: true` and ASan.
    /// Observed mutation results:
    /// - Removing `newPoint` (`m.points < most`), closing `made < faces`, raw zigzag `total * size <= left`,
    ///   or method-4 crease `uIdx + foundN <= crLen` individually triggers an ASan heap-buffer-overflow (RED).
    /// - Removing the closing-triangle check (`p == before(a)`) together with the `parted()` capacity guard
    ///   triggers an ASan heap-buffer-overflow on the `makeClosingOverflow` cases (RED); while
    ///   `p == before(a)` is intact, it shields `parted()` from receiving non-3-gon closing triangles.
    /// - `Step.s` and `order.visit` guards are defense-in-depth checks kept alongside the topology invariants.
    @Test func dracoTargetedHostileGuardBreaches() throws {
        // A. Hostile closing-triangle mesh (`p != before(a)` + seam-parted `out.points >= cornerCount` overflow):
        //    previously segfaulted even WITHOUT ASan on K=400, M=100 (and overflows ASan immediately on K=1, M=1).
        func makeClosingOverflow(k: Int, m: Int) -> [UInt8] {
            var steps: [Int] = []
            for _ in 0 ..< k { steps += [7, 5, 5] }
            for _ in 0 ..< m { steps.append(7) }
            let faces = steps.count + k
            let stepBytes = packPlainSteps(steps)
            let startFlags = encodeDracoFlags(
                Array(repeating: false, count: m) + Array(repeating: true, count: k),
                zero: 128
            )
            var b: [UInt8] = [0x44, 0x52, 0x41, 0x43, 0x4f, 2, 2, 1, 1, 0, 0, 0]
            b += varint(faces * 3) + varint(faces) + [1] + varint(steps.count) + varint(0) + varint(0)
            b += varint(stepBytes.count) + stepBytes + startFlags + [0, 1, 1]
            b += [1, 0, 1, 0, 1, 0, 1, 3, 0, 0, 0]
            b += [UInt8](repeating: 1, count: faces / 64 + 64)
            return b
        }
        for (k, m) in [(1, 1), (4, 2), (40, 10), (400, 100)] {
            let hostile = makeClosingOverflow(k: k, m: m)
            #expect(throws: DracoMesh.Failure.self) {
                try hostile.withUnsafeBytes { _ = try DracoMesh($0, position: 0, batch: nil, isolateAllocations: true) }
            }
        }
        // A2. Invalid 4-gon closing triangle without seam parting (`byDegree: true`): rejected immediately by the
        //     closing-triangle check `p == m.at(C.beforePos(a))` (if that check is removed alone, `attributes()` still
        //     rejects the resulting unvisited corner with `badCorner`).
        let closingNonTriangle = makeWalk0Draco(
            written: 12, faces: 4, steps: [7, 5, 5], startsZeroProb: 1,
            seams: 0, cornerParted: false, byDegree: true,
            posCoding: 0, posType: 5, posPayload: [UInt8](repeating: 0, count: 144)
        )
        #expect(throws: DracoMesh.Failure.self) {
            try closingNonTriangle.withUnsafeBytes { _ = try DracoMesh(
                $0,
                position: 0,
                batch: nil,
                isolateAllocations: true
            ) }
        }

        // B. `newPoint` guard (`m.points < most`): written=2, splits=0 => most=2, Step.e tries to allocate 3 points.
        let newPointOverflow = makeWalk0Draco(
            written: 2, faces: 1, steps: [7], splits: 0,
            posCoding: 0, posType: 5, posPayload: [UInt8](repeating: 0, count: 36)
        )
        #expect(throws: DracoMesh.Failure.self) {
            try newPointOverflow.withUnsafeBytes { _ = try DracoMesh(
                $0,
                position: 0,
                batch: nil,
                isolateAllocations: true
            ) }
        }

        // C. Closing-loop face-cap guard (`made < faces`): single triangle [7] has a valid 3-gon boundary (`p == before(a)` passes),
        //    so with faces=1 and starts=true, removing the `made < faces` guard overflows `pointP[3]` under ASan.
        let closingFaceCap = makeWalk0Draco(
            written: 3, faces: 1, steps: [7], startsZeroProb: 1,
            posCoding: 0, posType: 5, posPayload: [UInt8](repeating: 0, count: 36)
        )
        #expect(throws: DracoMesh.Failure.self) {
            try closingFaceCap
                .withUnsafeBytes { _ = try DracoMesh($0, position: 0, batch: nil, isolateAllocations: true) }
        }

        // D. `Step.s` + seam-parted (`order(byDegree: true/false)`): exercises Step.s vertex merge and parted traversal.
        let stepSParted = makeWalk0Draco(
            written: 9, faces: 3, steps: [7, 7, 1],
            seams: 1, seamZeroProb: 1, cornerParted: true, byDegree: true,
            posCoding: 0, posType: 5, posPayload: [UInt8](repeating: 0, count: 108)
        )
        Self.checkDraco(stepSParted, position: 0, batch: nil)
        let stepSPartedNoDeg = makeWalk0Draco(
            written: 9, faces: 3, steps: [7, 7, 1],
            seams: 1, seamZeroProb: 1, cornerParted: true, byDegree: false,
            posCoding: 0, posType: 5, posPayload: [UInt8](repeating: 0, count: 108)
        )
        Self.checkDraco(stepSPartedNoDeg, position: 0, batch: nil)

        // E. Uncompressed zigzag guard (`total * size <= bytes.left` and `(1...4).contains(size)`):
        //    3 vertices * 3 parts * 4 bytes = 36 bytes required, only 4 bytes supplied.
        let rawZigzagShort = makeWalk0Draco(
            written: 3, faces: 1, steps: [7],
            posCoding: 1, posType: 5,
            posPayload: [UInt8(bitPattern: Int8(-2)), 0, 4, 1, 2, 3, 4]
        )
        #expect(throws: DracoMesh.Failure.self) {
            try rawZigzagShort
                .withUnsafeBytes { _ = try DracoMesh($0, position: 0, batch: nil, isolateAllocations: true) }
        }
        let rawZigzagBadSize = makeWalk0Draco(
            written: 3, faces: 1, steps: [7],
            posCoding: 1, posType: 5,
            posPayload: [UInt8(bitPattern: Int8(-2)), 0, 5] + [UInt8](repeating: 0, count: 64)
        )
        #expect(throws: DracoMesh.Failure.self) {
            try rawZigzagBadSize.withUnsafeBytes { _ = try DracoMesh(
                $0,
                position: 0,
                batch: nil,
                isolateAllocations: true
            ) }
        }

        // F. `predict` method-4 crease guard (`uIdx + foundN <= crLen`):
        //    3 adjacent faces [7, 5, 5] (E, R, R) => 5 vertices; vertices 3 and 4 each find 1 parallelogram (`foundN=1`),
        //    so `u0` reads `cr0[0]` then `cr0[1]` past the 1-byte `cr0` allocation (`cn0=0`) -> ASan overflow without the guard.
        var method4Payload: [UInt8] = [4, 1, 0, 1] +
            [UInt8](repeating: 0, count: 15) // method=4, wrap=1, compressed=0, size=1, 15 deltas
        method4Payload += [0, 0, 0, 0] // cn0=0, cn1=0, cn2=0, cn3=0 (too short for two foundN=1 queries!)
        method4Payload += le32(0) + le32(100) // low=0, high=100
        let method4Post = leF32(0) + leF32(0) + leF32(0) + leF32(10) + [10]
        let method4CreaseOverflow = makeWalk0Draco(
            written: 5, faces: 3, steps: [7, 5, 5], byDegree: true,
            posCoding: 2, posType: 9, posPayload: method4Payload, posPostBytes: method4Post
        )
        #expect(throws: DracoMesh.Failure.self) {
            try method4CreaseOverflow.withUnsafeBytes { _ = try DracoMesh(
                $0,
                position: 0,
                batch: nil,
                isolateAllocations: true
            ) }
        }
    }

    /// Finding 2: every Double -> Int conversion in `BuildingRoofs` must guard NaN, ±Inf, and 1e20 (traps in `sampleGrid` without fix!).
    @Test func buildingRoofsHandlesNonFiniteAndHugeCoordinates() throws {
        func makeRoofs(_ tris: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)]) throws -> BuildingRoofs {
            let xyz = tris.flatMap { [$0.0, $0.1, $0.2] }, corners = (0 ..< xyz.count).map(Int32.init)
            return try xyz
                .withUnsafeBufferPointer { xp in try corners.withUnsafeBufferPointer { cp in try BuildingRoofs(
                    xyz: xp,
                    corners: cp
                ) } }
        }
        let roof = try makeRoofs([
            (SIMD3(0.0, 0.0, 10.0), SIMD3(10.0, 0.0, 10.0), SIMD3(0.0, 10.0, 10.0)),
        ])
        let hostileWalls: [(SIMD3<Double>, SIMD3<Double>, SIMD3<Double>)] = [
            (SIMD3(.nan, 0, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 5)),
            (SIMD3(.infinity, 0, 0), SIMD3(.infinity, 1, 0), SIMD3(.infinity, 0, 5)),
            (SIMD3(-.infinity, 0, 0), SIMD3(-.infinity, 1, 0), SIMD3(-.infinity, 0, 5)),
            (SIMD3(1e20, 0, 0), SIMD3(1e20, 10, 0), SIMD3(1e20, 0, 5)),
            (SIMD3(-1e20, 1e20, 0), SIMD3(-1e20, 1e20 + 10, 0), SIMD3(-1e20, 1e20, 5)),
            // Valid normal inside grid, huge coordinates far outside grid -> hits sampleGrid directly
            (SIMD3(1e20, 1e20, 0), SIMD3(1e20 + 1, 1e20, 0), SIMD3(1e20, 1e20, 5)),
        ]
        for w in hostileWalls {
            #expect(roof.sight(w.0, w.1, w.2) == .open)
        }
        #expect(roof.top(SIMD2(.nan, 0)) == -.infinity)
        #expect(roof.top(SIMD2(1e20, 1e20)) == -.infinity)
        #expect(roof.top(SIMD2(.infinity, -.infinity)) == -.infinity)

        // Constructing BuildingRoofs with NaN/±Inf/huge triangles must also never trap.
        let badRoof = try makeRoofs([
            (SIMD3(.nan, 0, 10), SIMD3(10, 0, 10), SIMD3(0, 10, 10)),
            (SIMD3(1e20, 0, 10), SIMD3(1e20 + 10, 0, 10), SIMD3(1e20, 10, 10)),
            (SIMD3(-1e308, 0, 10), SIMD3(1e308, 0, 10), SIMD3(0, 10, 10)),
        ])
        #expect(badRoof.top(SIMD2(1, 1)) == -.infinity)
    }

    /// Finding 3: valid sloped building where uphill corner (0, 40, 20) shares a floor triangle with (0, 0, 0) and (40, 0, 0)
    /// under a horizontal slab at z = 15 (centroid z ≈ 6.3 < 15 < 20): uphill corner MUST keep `foot = true` (red without fix!).
    @Test func buildingMeshSlopedWallFootUnderIntermediateSlab() throws {
        // Coordinates in tenths of a metre (node matrix scales by 0.1 at lat=0, lon=0 where glTF (up, north, -east) -> local (east, north, up)).
        func pt(_ east: Int32, _ north: Int32, _ up: Int32) -> (Int32, Int32, Int32) {
            (up, north, -east)
        }
        // 7 triangles = 21 unshared vertices (7 independent Step.e faces in walk=0 plainNumbers Int32):
        // 1. Sloped floor: (0,40,20), (0,0,0), (40,0,0)  -> centroid (14, 12.6, 6.3)
        // 2. Slab at z=15 covering centroid: (0,0,15), (40,0,15), (0,40,15) (note: at z=15, below uphill corner z=20!)
        //    Wait: keep slab corners slightly inset so slab doesn't sit on column (0,40), (0,0), (40,0):
        //    (5,5,15), (30,5,15), (5,30,15) -> covers centroid (14, 12.6) strictly inside!
        // 3-5. Three vertical walls (>= 25 tenths tall, up to z=60) giving all 3 floor corners isFoot == true:
        //    wall A: (0,0,0) -> (40,0,0) -> (40,0,60) and (0,0,0) -> (40,0,60) -> (0,0,60)
        //    wall B: (0,0,0) -> (0,40,20) -> (0,40,60) and (0,0,0) -> (0,40,60) -> (0,0,60)
        //    wall C: (40,0,0) -> (0,40,20) -> (0,40,60) and (40,0,0) -> (0,40,60) -> (40,0,60)
        // 6. Roof at z=60: (0,0,60), (40,0,60), (0,40,60)
        let tris: [((Int32, Int32, Int32), (Int32, Int32, Int32), (Int32, Int32, Int32))] = [
            (pt(0, 40, 20), pt(0, 0, 0), pt(40, 0, 0)), // sloped floor
            (pt(5, 5, 15), pt(30, 5, 15), pt(5, 30, 15)), // intermediate slab at z = 15
            (pt(0, 0, 0), pt(40, 0, 0), pt(40, 0, 60)), // wall A1
            (pt(0, 0, 0), pt(40, 0, 60), pt(0, 0, 60)), // wall A2
            (pt(0, 0, 0), pt(0, 40, 20), pt(0, 40, 60)), // wall B1
            (pt(0, 0, 0), pt(0, 40, 60), pt(0, 0, 60)), // wall B2
            (pt(40, 0, 0), pt(0, 40, 20), pt(0, 40, 60)), // wall C1
            (pt(40, 0, 0), pt(0, 40, 60), pt(40, 0, 60)), // wall C2
        ]
        var payload: [UInt8] = []
        // Order of vertices in walk=0 all-E faces: for each face f, visit order is corner 3f+1, 3f+2, 3f+0!
        for t in tris {
            for p in [t.1, t.2, t.0] {
                payload += le32(UInt32(bitPattern: p.0))
                payload += le32(UInt32(bitPattern: p.1))
                payload += le32(UInt32(bitPattern: p.2))
            }
        }
        let draco = makeWalk0Draco(
            written: tris.count * 3, faces: tris.count,
            steps: Array(repeating: 7, count: tris.count),
            byDegree: true, posCoding: 0, posType: 5, posPayload: payload
        )
        let gltf = """
        {"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0,"scale":[0.1,0.1,0.1]}],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]}],"bufferViews":[{"byteOffset":0,"byteLength":\(draco.count)}]}
        """
        let b3dm = wrapB3DM(ft: #"{"RTC_CENTER":[6378637,0,0]}"#, bt: "{}", gltf: gltf, bin: draco)
        let file = try BuildingFile(b3dm)
        let built = try BuildingMesh(file, origin: CLLocationCoordinate2D(latitude: 0, longitude: 0))
        let mesh = try #require(built)
        // Uphill corner (east=0, north=40 tenths) must have `BuildingVertex.foot` set!
        let uphillVerts = mesh.vertices.filter { abs(Int($0.x)) <= 1 && abs(Int($0.y) - 40) <= 1 && Int($0.z) < 150 }
        #expect(!uphillVerts.isEmpty)
        #expect(uphillVerts.contains { ($0.building & BuildingVertex.foot) != 0 })
    }

    /// Findings 5 & 7b: high-degree vertex bucket uses O(n log n) sort fallback, and two `BuildingFaces` sharing one
    /// `BuildingFacesScratch` never overwrite each other's curved-roof `normal(_:at:)`.
    @Test func buildingFacesHighDegreeVertexAndScratchIsolation() {
        // 1. High-degree fan of 4,000 triangles sharing vertex 0 (would be O(n^2) ~8M swaps with pure insertion sort).
        let fanN = 4000
        var fanPts: [SIMD3<Int32>] = [SIMD3(0, 0, 100)]
        fanPts.reserveCapacity(fanN + 2)
        for i in 0 ... fanN {
            let a = Double(i) * (2 * .pi / Double(fanN))
            fanPts.append(SIMD3(Int32((cos(a) * 5000).rounded()), Int32((sin(a) * 5000).rounded()), 0))
        }
        var fanTris: [SIMD3<Int32>] = []
        fanTris.reserveCapacity(fanN)
        for i in 0 ..< fanN {
            fanTris.append(SIMD3(0, Int32(i + 1), Int32(i + 2)))
        }
        let fan = BuildingFaces(fanPts, isFoot: Array(repeating: false, count: fanPts.count), fanTris)
        #expect(fan.triangles.count == fanN && !fan.normals.isEmpty)

        // 2. Two curved roofs sharing ONE BuildingFacesScratch must remain completely independent (red without Finding 7b fix!).
        let scratch = BuildingFacesScratch()
        // Curved roof A (two narrow roof facets meeting at ~22.6° along X, cos=0.923 > 0.819):
        let ptsA: [SIMD3<Int32>] = [
            SIMD3(0, 0, 20), SIMD3(30, 0, 26), SIMD3(30, 40, 26), SIMD3(0, 40, 20),
            SIMD3(60, 0, 20), SIMD3(60, 40, 20),
        ]
        let trisA: [SIMD3<Int32>] = [
            SIMD3(0, 1, 2), SIMD3(0, 2, 3),
            SIMD3(1, 4, 5), SIMD3(1, 5, 2),
        ]
        let facesA = BuildingFaces(ptsA, isFoot: Array(repeating: false, count: ptsA.count), trisA, scratch: scratch)
        #expect(facesA.hasBent)
        let ridgePtA = Int32(facesA.points.firstIndex(of: SIMD3(30, 0, 26))!)
        let face0A = facesA.faces[0]
        let bentBefore = facesA.normal(face0A, at: ridgePtA)
        #expect(simd_distance(bentBefore, facesA.normals[Int(face0A)]) > 0.05)

        // Curved roof B (rotated 90° around Z so bent normals differ completely), built with the SAME scratch!
        let ptsB: [SIMD3<Int32>] = [
            SIMD3(0, 0, 20), SIMD3(0, 30, 26), SIMD3(40, 30, 26), SIMD3(40, 0, 20),
            SIMD3(0, 60, 20), SIMD3(40, 60, 20),
        ]
        let trisB: [SIMD3<Int32>] = [
            SIMD3(0, 2, 1), SIMD3(0, 3, 2),
            SIMD3(1, 5, 4), SIMD3(1, 2, 5),
        ]
        let facesB = BuildingFaces(ptsB, isFoot: Array(repeating: false, count: ptsB.count), trisB, scratch: scratch)
        #expect(facesB.hasBent)

        // facesA must still return its exact original bent normal after facesB reused `scratch`!
        #expect(facesA.normal(face0A, at: ridgePtA) == bentBefore)

        // Empty BuildingFaces must return empty from coarser without force-unwrapping nil baseAddress.
        let empty = BuildingFaces([], isFoot: [], [], scratch: scratch)
        #expect(empty.coarser(12).isEmpty)
        #expect(empty.coarserInto(12, scratch: scratch))
    }

    /// Findings 4 & 6: JSON numbers >= 18 digits, 16-digit 0-ULP decimals, `\u` escapes in keys, populated `table.kind`
    /// and `table.name`, node cycles (`Failure.damaged`), and deep JSON nesting (`Failure.notAFile`).
    @Test func buildingFileJSONPrecisionEscapedKeysTableColumnsNodeCyclesAndDeepJSON() throws {
        let tri1Raw: [UInt8] = [0, 0, 0, 10, 0, 0, 0, 10, 0].flatMap { le32(UInt32($0)) }
        let draco = makeWalk0Draco(written: 3, faces: 1, steps: [7], posCoding: 0, posType: 5, posPayload: tri1Raw)

        // 1. \u escapes in keys, 16-digit exact decimals (0 ULP), >= 18-digit numbers in JSON (exercising Double(String) fallback while keeping `maxTransformValue` and metre bounds), and table.kind / table.name populated.
        let ft = #"{"\u0052TC_CENTER":[4301234.123456789012, 612345.678901234, 4600000.987654321]}"#
        let bt = #"{"DACH_\u004dAX":[540.1234567890123,"612.9876543210987",540.12345678901234567],"GELAENDE\u0050UNKT":[420.1111111111111,430.5,440.25],"OBJEKT\u0041RT":["Gebaeude Einzelhaus","Offenes Gebaeude","Nebengebaeude"],"gml\u003aid":["ID_12345678-1234-5678-9abc-def012345678","ID_abcdef01-2345-6789-abcd-ef0123456789","ID_00000000-0000-0000-0000-000000000001"]}"#
        let gltf = """
        {"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"buffer\\u0056iew":0,"attributes":{"\\u0050OSITION":0}}}}]}],"bufferViews":[{"byteOffset":0,"byteLength":\(draco.count)}]}
        """
        let file = try BuildingFile(wrapB3DM(ft: ft, bt: bt, gltf: gltf, bin: draco))
        #expect(file.middle.x.bitPattern == Double("4301234.123456789012")!.bitPattern)
        #expect(file.middle.y.bitPattern == Double("612345.678901234")!.bitPattern)
        #expect(file.middle.z.bitPattern == Double("4600000.987654321")!.bitPattern)
        #expect(file.table.top.count == 3)
        #expect(file.table.top[0]?.bitPattern == Double("540.1234567890123")!.bitPattern)
        #expect(file.table.top[1]?.bitPattern == Double("612.9876543210987")!.bitPattern)
        #expect(file.table.top[2]?.bitPattern == Double("540.12345678901234567")!.bitPattern)
        // Out-of-range RTC_CENTER (> maxTransformValue) must still be refused.
        let hugeCenter = #"{"RTC_CENTER":[4301234, 12345678901234567890, 4600000]}"#
        #expect(throws: BuildingFile.Failure.notAFile) {
            _ = try BuildingFile(wrapB3DM(ft: hugeCenter, bt: bt, gltf: gltf, bin: draco))
        }
        #expect(file.table.ground[0]?.bitPattern == Double("420.1111111111111")!.bitPattern)
        #expect(file.table.kind == ["Gebaeude Einzelhaus", "Offenes Gebaeude", "Nebengebaeude"])
        #expect(file.table.name == [
            "ID_12345678-1234-5678-9abc-def012345678",
            "ID_abcdef01-2345-6789-abcd-ef0123456789",
            "ID_00000000-0000-0000-0000-000000000001"
        ])

        // 2. Node cycle in glTF must throw `BuildingFile.Failure.damaged`, never loop forever.
        let cyclicGLTF = #"{"scenes":[{"nodes":[0]}],"nodes":[{"children":[1,1]},{"children":[0,0]}],"meshes":[],"bufferViews":[]}"#
        #expect(throws: BuildingFile.Failure.damaged) {
            _ = try BuildingFile(wrapB3DM(gltf: cyclicGLTF, bin: draco))
        }

        // 3. Deep JSON nesting (100 levels) must throw `BuildingFile.Failure.notAFile`, never stack-overflow.
        let deepArr = String(repeating: "[", count: 100) + "0" + String(repeating: "]", count: 100)
        #expect(throws: BuildingFile.Failure.notAFile) {
            _ = try BuildingFile(wrapB3DM(bt: #"{"extra":\#(deepArr)}"#, gltf: gltf, bin: draco))
        }
        let deepObj = String(repeating: #"{"a":"#, count: 100) + "0" + String(repeating: "}", count: 100)
        #expect(throws: BuildingFile.Failure.notAFile) {
            _ = try BuildingFile(wrapB3DM(bt: deepObj, gltf: gltf, bin: draco))
        }
    }

    /// Time-free complexity & amplification checks:
    /// 1. Cumulative `Step.s` split-walk cap blocks O(M*N) crafted `E*M + E + R*(N-1) + (S,C,C)*M` bitstreams.
    /// 2. `BuildingFile` decodes each shared glTF primitive once across many referencing nodes and caps cumulative output corners.
    @Test func dracoCumulativeSplitWalkCapAndBuildingFileSharedMeshCap() throws {
        // 1a. Moderate valid S/C/C mesh (N=20, M=10 => 60 faces, 180 corners, ~450 walk steps <= 1440 cap): decodes cleanly.
        func makeQuadraticSplitWalk(n: Int, m: Int) -> [UInt8] {
            var steps = [Int](repeating: 7, count: m)
            steps.append(7)
            steps.append(contentsOf: repeatElement(5, count: n - 1))
            for _ in 0 ..< m { steps += [1, 0, 0] }
            let faces = steps.count
            let payload: [UInt8] = [UInt8(bitPattern: Int8(-2)), 1] + ransZeroSymbols(length: 8)
            let post: [UInt8] = leF32(0) + leF32(0) + leF32(0) + leF32(10) + [10]
            return makeWalk0Draco(
                written: faces * 3, faces: faces, steps: steps,
                byDegree: true, posCoding: 2, posType: 9,
                posPayload: payload, posPostBytes: post
            )
        }
        let moderate = makeQuadraticSplitWalk(n: 20, m: 10)
        let ok = try moderate.withUnsafeBytes { try DracoMesh($0, position: 0, batch: nil, isolateAllocations: true) }
        #expect(ok.corners.count == 180 && ok.splitWalkSteps > 0 && ok.splitWalkSteps <= 180 * 8)

        // 1b. Adversarial quadratic S/C/C mesh (N=80, M=60 => 320 faces, 960 corners; max single walk = 257 <= 960,
        //     but cumulative walk = 10,110 > 8 * 960 = 7,680): must throw `DracoMesh.Failure.damaged` (red without cumulative cap).
        let quadratic = makeQuadraticSplitWalk(n: 80, m: 60)
        do {
            try quadratic.withUnsafeBytes { _ = try DracoMesh($0, position: 0, batch: nil, isolateAllocations: true) }
            Issue.record("expected DracoMesh.Failure.damaged")
        } catch DracoMesh.Failure.damaged {
        }

        // 2a. 500 glTF nodes sharing one Draco primitive: must decode the primitive exactly ONCE (time-free count check).
        let tri1Raw: [UInt8] = [0, 0, 0, 10, 0, 0, 0, 10, 0].flatMap { le32(UInt32($0)) }
        let draco1 = makeWalk0Draco(written: 3, faces: 1, steps: [7], posCoding: 0, posType: 5, posPayload: tri1Raw)
        let childRefs500 = Array(repeating: "1", count: 500).joined(separator: ",")
        let gltf500 = """
        {"scenes":[{"nodes":[0]}],"nodes":[{"children":[\(childRefs500)]},{"mesh":0}],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]}],"bufferViews":[{"byteOffset":0,"byteLength":\(draco1.count)}]}
        """
        let shared = try BuildingFile(wrapB3DM(gltf: gltf500, bin: draco1), isolateAllocations: true)
        #expect(shared.meshes.count == 500 && shared.decodedPrimitiveCount == 1)

        // 2b. 2,000 references to a 2,000-face (6,000-corner) Draco mesh => 12,000,000 corners > 10,000,000 cap: must throw `.damaged`.
        let bigSteps = [7] + [Int](repeating: 5, count: 1999)
        let bigPayload: [UInt8] = [UInt8(bitPattern: Int8(-2)), 1] + ransZeroSymbols(length: 8)
        let bigPost: [UInt8] = leF32(0) + leF32(0) + leF32(0) + leF32(10) + [10]
        let dracoBig = makeWalk0Draco(
            written: 2002, faces: 2000, steps: bigSteps,
            byDegree: true, posCoding: 2, posType: 9,
            posPayload: bigPayload, posPostBytes: bigPost
        )
        let childRefs2000 = Array(repeating: "1", count: 2000).joined(separator: ",")
        let gltfBomb = """
        {"scenes":[{"nodes":[0]}],"nodes":[{"children":[\(childRefs2000)]},{"mesh":0}],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]}],"bufferViews":[{"byteOffset":0,"byteLength":\(dracoBig.count)}]}
        """
        #expect(throws: BuildingFile.Failure.damaged) {
            _ = try BuildingFile(wrapB3DM(gltf: gltfBomb, bin: dracoBig), isolateAllocations: true)
        }

        // 2c. Single Draco header claiming 4,000,000 faces (12,000,000 > DracoMesh.maxCorners) with enough trailing bytes
        //     to pass `faces <= bytes.left * 64` must be rejected up front before allocating buffers.
        var hugeFaceHdr: [UInt8] = [0x44, 0x52, 0x41, 0x43, 0x4f, 2, 2, 1, 1, 0, 0, 0]
        hugeFaceHdr += varint(4_000_000) + varint(4_000_000) + [0] + varint(4_000_000) + varint(0)
        hugeFaceHdr += [UInt8](repeating: 0, count: 4_000_000 / 64 + 64)
        do {
            try hugeFaceHdr.withUnsafeBytes { _ = try DracoMesh($0, position: 0, batch: nil, isolateAllocations: true) }
            Issue.record("expected DracoMesh.Failure.damaged")
        } catch DracoMesh.Failure.damaged {
        }

        // 2d. Single glTF node whose mesh lists 5,000 primitives must hit the 4,096 visit cap and throw `.damaged`.
        let primJson = #"{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}"#
        let prims5000 = Array(repeating: primJson, count: 5000).joined(separator: ",")
        let gltfManyPrims = """
        {"scenes":[{"nodes":[0]}],"nodes":[{"mesh":0}],"meshes":[{"primitives":[\(prims5000)]}],"bufferViews":[{"byteOffset":0,"byteLength":\(draco1.count)}]}
        """
        #expect(throws: BuildingFile.Failure.damaged) {
            _ = try BuildingFile(wrapB3DM(gltf: gltfManyPrims, bin: draco1), isolateAllocations: true)
        }
    }

    /// Lists of tens of thousands of entries, of next to nothing each, are no building tile; what a real one has a thousand times over is read.
    @Test func endlessListsInAFileAreRefused() throws {
        let tri1Raw: [UInt8] = [0, 0, 0, 10, 0, 0, 0, 10, 0].flatMap { le32(UInt32($0)) }
        let draco = makeWalk0Draco(written: 3, faces: 1, steps: [7], posCoding: 0, posType: 5, posPayload: tri1Raw)
        let lists = [
            ("scenes", #"{"nodes":[0]}"#), ("nodes", #"{"mesh":0}"#), (
                "bufferViews",
                #"{"byteOffset":0,"byteLength":\#(draco.count)}"#
            ),
            (
                "meshes",
                #"{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]}"#
            ),
        ]
        for long in lists.map(\.0) {
            func file(_ more: Int) -> Data {
                let text = lists.map { name, entry in
                    let rest = name == long ? String(repeating: ",0", count: more) : ""
                    return #""\#(name)":[\#(entry)\#(rest)]"#
                }
                return wrapB3DM(gltf: "{\(text.joined(separator: ","))}", bin: draco)
            }
            #expect(try BuildingFile(file(3000)).meshes.count == 1, "\(long)")
            #expect(throws: BuildingFile.Failure.damaged, "\(long)") { _ = try BuildingFile(file(70_000)) }
        }
    }

    /// `TileFeed` runs building decoders with `always: true` so a downloaded tile is decoded and kept even if the map moves on.
    @Test func cancelledTaskStillDecodesCompleteTile() async throws {
        let data = try Self.b3dmFixture()
        // Include a 5,000-face mesh (> 4,096 steps) and a 300-node glTF (> 256 visits) so any Task.isCancelled check turns this red.
        let denseSteps = [7] + [Int](repeating: 5, count: 4999)
        let densePayload: [UInt8] = [UInt8(bitPattern: Int8(-2)), 1] + ransZeroSymbols(length: 8)
        let densePost: [UInt8] = leF32(0) + leF32(0) + leF32(0) + leF32(10) + [10]
        let denseDraco = makeWalk0Draco(
            written: 5002, faces: 5000, steps: denseSteps,
            byDegree: true, posCoding: 2, posType: 9,
            posPayload: densePayload, posPostBytes: densePost
        )
        let refs300 = Array(repeating: "1", count: 300).joined(separator: ",")
        let gltf300 = """
        {"scenes":[{"nodes":[0]}],"nodes":[{"children":[\(refs300)]},{"mesh":0}],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]}],"bufferViews":[{"byteOffset":0,"byteLength":\(denseDraco.count)}]}
        """
        let denseB3DM = wrapB3DM(gltf: gltf300, bin: denseDraco)
        let task = Task.detached { () throws -> (meshes: Int, vertices: Int, indices: Int, denseMeshes: Int) in
            while !Task.isCancelled { await Task.yield() }
            let file = try BuildingFile(data, isolateAllocations: true)
            let mesh = try #require(try BuildingMesh(file, origin: Self.cell.middle))
            let dense = try BuildingFile(denseB3DM, isolateAllocations: true)
            return (file.meshes.count, mesh.vertices.count, mesh.indices.count, dense.meshes.count)
        }
        task.cancel()
        let result = try await task.value
        #expect(result.meshes == 2 && result.vertices == 616 && result.indices == 2883 && result.denseMeshes == 300)
    }

    /// Decode work caps bound skipped attributes, repeated roof rasterization, and quadratic wall-feet checks.
    @Test func decodeTimeWorkCaps() throws {
        // 1. Draco: 200 decoders × 16 skipped attributes × 4 parts over 5,002 vertices = 64,025,600 > 50,000,000 cap -> throws `.damaged` fast.
        let faces = 5_000, written = faces + 2
        let steps = [7] + [Int](repeating: 5, count: faces - 1)
        var draco: [UInt8] = [0x44, 0x52, 0x41, 0x43, 0x4f, 2, 2, 1, 1, 0, 0]
        draco.append(0) // walk = 0
        draco += varint(written)
        draco += varint(faces)
        draco.append(0) // seams = 0
        draco += varint(steps.count)
        draco += varint(0) // splits = 0
        draco += varint(0) // split jumps = 0
        let stepBytes = packPlainSteps(steps)
        draco += varint(stepBytes.count)
        draco += stepBytes
        draco += encodeDracoFlags(Array(repeating: false, count: faces), zero: 128)
        let decoders = 200
        draco.append(UInt8(decoders))
        for _ in 0 ..< decoders {
            draco.append(UInt8(bitPattern: Int8(-1)))
            draco.append(0)
            draco.append(0)
        }
        for _ in 0 ..< decoders {
            draco += varint(16)
            for a in 0 ..< 16 {
                // Unneeded skipped attribute (id = 99 + a, parts = 4)
                draco += [1, 5, 4, 0] + varint(99 + a)
            }
            for _ in 0 ..< 16 { draco.append(1) } // coding = 1 (integer)
        }
        // Payload for each skipped attribute: method = -2, compressed = 1, mode-0 rANS zero-length tags
        let mode0ZeroTag: [UInt8] = [UInt8(bitPattern: Int8(-2)), 1, 0] + Array(ransZeroSymbols(length: 5).dropFirst(2))
        for _ in 0 ..< (decoders * 16) { draco += mode0ZeroTag }
        do {
            try draco.withUnsafeBytes { _ = try DracoMesh($0, position: 0, batch: nil, isolateAllocations: true) }
            Issue.record("expected DracoMesh.Failure.damaged on symbol work cap")
        } catch DracoMesh.Failure.damaged {
        }

        // 2. BuildingRoofs: 250 repeated full-grid roof triangles (1001×1001 cells each = 250M > 100M cap) throws `.damaged`.
        var roofXYZ: [SIMD3<Double>] = []
        var roofCorners: [Int32] = []
        roofXYZ.reserveCapacity(250 * 3)
        roofCorners.reserveCapacity(250 * 3)
        for i in 0 ..< 250 {
            let base = Int32(i * 3)
            let z = 10.0 + Double(i) * 0.01
            roofXYZ.append(SIMD3(0, 0, z))
            roofXYZ.append(SIMD3(500, 0, z))
            roofXYZ.append(SIMD3(0, 500, z))
            roofCorners.append(base); roofCorners.append(base + 1); roofCorners.append(base + 2)
        }
        #expect(throws: BuildingFile.Failure.damaged) {
            try roofXYZ.withUnsafeBufferPointer { xp in
                try roofCorners.withUnsafeBufferPointer { cp in
                    _ = try BuildingRoofs(xyz: xp, corners: cp)
                }
            }
        }

        // 3. BuildingMesh wall-feet work cap: 1 building at lat=0, lon=0 (exact integer metres: glTF (up, north, -east) -> local (east, north, up))
        //    composed of 480 translated copies of a 16-flat + 9-wall strip (12,001 faces < 20,000 box cap;
        //    7,680 flat foot tris × 7,681 across tris = 58.99M > 50M cap) throws `.damaged`.
        func pt(_ east: Int32, _ north: Int32, _ up: Int32) -> (Int32, Int32, Int32) {
            (up, north, -east)
        }
        var stripTris: [((Int32, Int32, Int32), (Int32, Int32, Int32), (Int32, Int32, Int32))] = []
        stripTris.reserveCapacity(25)
        for k in Int32(0) ..< 8 {
            let b0 = pt(k, 0, 3), b1 = pt(k + 1, 0, 3), t0 = pt(k, 1, 3), t1 = pt(k + 1, 1, 3)
            stripTris.append((b0, b1, t0))
            stripTris.append((b1, t1, t0))
        }
        for k in Int32(0) ..< 9 {
            stripTris.append((pt(k, 0, 3), pt(k, 0, 6), pt(k, 1, 6)))
        }
        var unitPos: [UInt8] = []
        // walk=0 all-E faces visit vertices in order (t.1, t.2, t.0) per face.
        for t in stripTris {
            for p in [t.1, t.2, t.0] {
                unitPos += le32(UInt32(bitPattern: p.0)) + le32(UInt32(bitPattern: p.1)) + le32(UInt32(bitPattern: p.2))
            }
        }
        let stripDraco = makeWalk0Draco(
            written: stripTris.count * 3, faces: stripTris.count,
            steps: [Int](repeating: 7, count: stripTris.count),
            byDegree: true, posCoding: 0, posType: 5, posPayload: unitPos
        )
        // Single anchor triangle at up=0 m so footZ = 0.3 m < 3 m.
        let anchorTri = (pt(-10, -10, 0), pt(-9, -10, 0), pt(-10, -9, 0))
        var anchorPos: [UInt8] = []
        for p in [anchorTri.1, anchorTri.2, anchorTri.0] {
            anchorPos += le32(UInt32(bitPattern: p.0)) + le32(UInt32(bitPattern: p.1)) + le32(UInt32(bitPattern: p.2))
        }
        let anchorDraco = makeWalk0Draco(
            written: 3, faces: 1, steps: [7],
            byDegree: true, posCoding: 0, posType: 5, posPayload: anchorPos
        )
        var bin = stripDraco
        while bin.count % 4 != 0 { bin.append(0) }
        let anchorOffset = bin.count
        bin += anchorDraco

        let copies = 480
        var nodes: [String] = []
        nodes.reserveCapacity(copies + 2)
        let childrenList = (1 ... (copies + 1)).map(String.init).joined(separator: ",")
        nodes.append(#"{"children":[\#(childrenList)]}"#)
        nodes.append(#"{"mesh":1}"#) // anchor triangle at up=0
        for i in 0 ..< copies {
            let east = (i % 24) * 12
            let north = (i / 24) * 3
            // glTF translation (up=0, north, -east)
            nodes.append(#"{"mesh":0,"translation":[0,\#(north),\#(-east)]}"#)
        }
        let gltf = """
        {"scenes":[{"nodes":[0]}],"nodes":[\(nodes.joined(separator: ","))],"meshes":[{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":0,"attributes":{"POSITION":0}}}}]},{"primitives":[{"mode":4,"extensions":{"KHR_draco_mesh_compression":{"bufferView":1,"attributes":{"POSITION":0}}}}]}],"bufferViews":[{"byteOffset":0,"byteLength":\(stripDraco.count)},{"byteOffset":\(anchorOffset),"byteLength":\(anchorDraco.count)}]}
        """
        let wfFile = try BuildingFile(
            wrapB3DM(ft: #"{"RTC_CENTER":[6378137,0,0]}"#, gltf: gltf, bin: bin),
            isolateAllocations: true
        )
        #expect(throws: BuildingFile.Failure.damaged) {
            _ = try BuildingMesh(wfFile, origin: CLLocationCoordinate2D(latitude: 0, longitude: 0))
        }
    }

    /// Number arrays inside glTF scenes, nodes, and feature tables enforce length and finite value bounds before use.
    @Test func gltfNumberArraysCheckLengthAndRange() throws {
        func wrapB3DM(ft: String = #"{"RTC_CENTER":[4300000,600000,4600000]}"#, gltf: String) -> Data {
            func pad4(_ s: String) -> [UInt8] {
                var b = [UInt8](s.utf8)
                while b.count % 4 != 0 { b.append(0x20) }
                return b
            }
            func words(_ v: [UInt32]) -> [UInt8] {
                var out: [UInt8] = []
                for n in v { withUnsafeBytes(of: n.littleEndian) { out.append(contentsOf: $0) } }
                return out
            }
            let ftB = pad4(ft), btB = pad4("{}"), jB = pad4(gltf)
            let glbLen = UInt32(20 + jB.count + 8)
            let totalLen = UInt32(28 + ftB.count + btB.count) + glbLen
            var out: [UInt8] = []
            out.append(contentsOf: "b3dm".utf8)
            out.append(contentsOf: words([1, totalLen, UInt32(ftB.count), 0, UInt32(btB.count), 0]))
            out.append(contentsOf: ftB); out.append(contentsOf: btB)
            out.append(contentsOf: "glTF".utf8)
            out.append(contentsOf: words([2, glbLen, UInt32(jB.count), 0x4e4f_534a]))
            out.append(contentsOf: jB)
            out.append(contentsOf: words([0, 0x004e_4942]))
            return Data(out)
        }
        let manyNodes = Array(repeating: "0", count: 4097).joined(separator: ",")
        let tooLongMatrix = Array(repeating: "1", count: 17).joined(separator: ",")
        let badGLTFs = [
            #"{"scenes":[{"nodes":[\#(manyNodes)]}],"nodes":[{}]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"children":[\#(manyNodes)]}]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"matrix":[\#(tooLongMatrix)]}]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"matrix":[1e308,0,0,0,0,1,0,0,0,0,1,0,0,0,0,1]}]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"rotation":[0,0,0,0]}]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"translation":[1e12,0,0]}]}"#,
            #"{"scenes":[{"nodes":[0]}],"nodes":[{"scale":[1,2,3,4]}]}"#,
        ]
        for gltf in badGLTFs {
            #expect(throws: BuildingFile.Failure.damaged) { _ = try BuildingFile(wrapB3DM(gltf: gltf)) }
        }
        #expect(throws: BuildingFile.Failure.notAFile) {
            _ = try BuildingFile(wrapB3DM(ft: #"{"RTC_CENTER":[1e300,0,0]}"#, gltf: "{}"))
        }
        #expect(throws: BuildingFile.Failure.damaged) {
            _ = try BuildingFile(wrapB3DM(ft: #"{"RTC_CENTER":[1,2,3,4]}"#, gltf: "{}"))
        }
    }

    /// `LandMesh.calm` stops cleanly at its grid-cell work cap even at `QuantizedMesh.most` (500,000) full-tile overlapping triangles.
    @Test func landMeshCalmBoundsWorkAtMaxTriangles() {
        var points = [
            LandMesh.Point(x: 0, y: 0, h: 0, lean: SIMD2(10, 20)),
            LandMesh.Point(x: 32767, y: 0, h: 65535, lean: SIMD2(10, 20)),
            LandMesh.Point(x: 0, y: 32767, h: 32767, lean: SIMD2(10, 20)),
            LandMesh.Point(x: 16384, y: 16384, h: 32767, lean: SIMD2(15, 25)),
        ]
        var triangles = [UInt32]()
        triangles.reserveCapacity(QuantizedMesh.most * 3)
        for _ in 0 ..< QuantizedMesh.most {
            triangles.append(0); triangles.append(1); triangles.append(2)
        }
        let before = points[3].lean
        LandMesh.calm(&points, triangles, range: 1000, wide: 500, tall: 500)
        // Bailing out at `maxCalmWork` preserves measured normals instead of rasterizing 4.7 billion cells.
        #expect(points[3].lean == before)
    }
}
