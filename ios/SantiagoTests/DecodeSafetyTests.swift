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
        try Data(contentsOf: RepoFiles.root.appendingPathComponent("tools/fixtures/swissbuildings3d-sb3_0-11-1320-1630.b3dm"))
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
            func word(_ at: Int) -> Int { Int(UInt32(littleEndian: b.loadUnaligned(fromByteOffset: at, as: UInt32.self))) }
            guard b.count >= 28 else { return }
            let s0 = word(12), s1 = word(16), s2 = word(20), s3 = word(24)
            let glb = 28 + s0 + s1 + s2 + s3
            guard glb + 20 <= b.count else { return }
            let jLen = word(glb + 12)
            let jData = Data(b[(glb + 20)..<(glb + 20 + jLen)])
            let binAt = glb + 20 + jLen
            guard binAt + 8 <= b.count else { return }
            let binLen = word(binAt)
            let binStart = binAt + 8
            guard let json = try? JSONSerialization.jsonObject(with: jData) as? [String: Any],
                  let views = json["bufferViews"] as? [[String: Any]],
                  let meshes = json["meshes"] as? [[String: Any]] else { return }
            for mesh in meshes {
                for p in mesh["primitives"] as? [[String: Any]] ?? [] {
                    guard let ext = (p["extensions"] as? [String: Any])?["KHR_draco_mesh_compression"] as? [String: Any],
                          let bv = ext["bufferView"] as? Int, bv >= 0, bv < views.count,
                          let attrs = ext["attributes"] as? [String: Int],
                          let pos = attrs["POSITION"] else { continue }
                    let v = views[bv]
                    let off = v["byteOffset"] as? Int ?? 0
                    let len = v["byteLength"] as? Int ?? 0
                    guard off >= 0, len > 0, off + len <= binLen, binStart + off + len <= b.count else { continue }
                    let slice = Data(b[(binStart + off)..<(binStart + off + len)])
                    out.append((slice, pos, attrs["_BATCHID"]))
                }
            }
        }
        #expect(!out.isEmpty)
        return out
    }

    private static func checkDraco(_ bytes: [UInt8], position: Int, batch: Int?) {
        let decoded = bytes.withUnsafeBytes { try? DracoMesh($0, position: position, batch: batch) }
        if let m = decoded {
            let vCount = m.positions.count / 3
            #expect(m.positions.count % 3 == 0 && vCount > 0)
            #expect(m.corners.count % 3 == 0)
            for c in m.corners { #expect(c >= 0 && Int(c) < vCount) }
            if !m.batches.isEmpty { #expect(m.batches.count == m.corners.count) }
        }
    }

    private static func checkBuilding(_ data: Data) {
        guard let file = try? BuildingFile(data),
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
            let ok = try good.withUnsafeBytes { try DracoMesh($0, position: pos, batch: batch) }
            #expect(!ok.positions.isEmpty && !ok.corners.isEmpty)

            // 1. Cut at every header length, strided interior lengths, and every tail length.
            let headEnd = min(good.count, 256)
            for n in 0..<headEnd { Self.checkDraco(Array(good.prefix(n)), position: pos, batch: batch) }
            for n in stride(from: headEnd, to: max(headEnd, good.count - 64), by: 19) {
                Self.checkDraco(Array(good.prefix(n)), position: pos, batch: batch)
            }
            for n in max(0, good.count - 64)..<good.count {
                Self.checkDraco(Array(good.prefix(n)), position: pos, batch: batch)
            }

            // 2. Seeded single- and multi-byte flips across the Draco bitstream.
            for _ in 0..<400 {
                var bad = good
                let flips = Int.random(in: 1...8, using: &rng)
                for _ in 0..<flips {
                    let at = Int.random(in: 0..<bad.count, using: &rng)
                    bad[at] ^= UInt8.random(in: 1...255, using: &rng)
                }
                if Bool.random(using: &rng) {
                    let cut = Int.random(in: 1..<bad.count, using: &rng)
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
            for off in 11..<min(good.count, 96) {
                for hv in hugeVarints where off + hv.count <= good.count {
                    var bad = good
                    for k in 0..<hv.count { bad[off + k] = hv[k] }
                    Self.checkDraco(bad, position: pos, batch: batch)
                }
            }

            // 4. Random garbage and valid-magic random payloads.
            let dracoMagic: [UInt8] = [0x44, 0x52, 0x41, 0x43, 0x4f, 2, 2, 1, 1, 0, 0]
            for i in 0..<100 {
                let len = Int.random(in: 0...256, using: &rng)
                var garbage = [UInt8](repeating: 0, count: len)
                for j in 0..<len { garbage[j] = UInt8.random(in: 0...255, using: &rng) }
                if i % 2 == 0, len >= dracoMagic.count {
                    for j in 0..<dracoMagic.count { garbage[j] = dracoMagic[j] }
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
        for n in 0..<headEnd { Self.checkBuilding(Data(good.prefix(n))) }
        for n in stride(from: headEnd, to: max(headEnd, good.count - 64), by: 73) {
            Self.checkBuilding(Data(good.prefix(n)))
        }
        for n in max(0, good.count - 64)..<good.count {
            Self.checkBuilding(Data(good.prefix(n)))
        }

        // 2. Huge counts and offsets in b3dm header (byteLength, s0, s1, s2, s3) and GLB chunk headers.
        let hugeWords: [UInt32] = [0, 1, 0x0010_0000, 0x7fff_ffff, 0x8000_0000, 0xffff_fff0, 0xffff_ffff]
        let s0 = Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 12, as: UInt32.self) }))
        let s1 = Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt32.self) }))
        let s2 = Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 20, as: UInt32.self) }))
        let s3 = Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 24, as: UInt32.self) }))
        let glbAt = 28 + s0 + s1 + s2 + s3
        let jLen = Int(UInt32(littleEndian: raw.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: glbAt + 12, as: UInt32.self) }))
        let binAt = glbAt + 20 + jLen
        let headerOffsets = [8, 12, 16, 20, 24, glbAt + 8, glbAt + 12, binAt]
        for off in headerOffsets where off + 4 <= good.count {
            for w in hugeWords {
                var bad = good
                withUnsafeBytes(of: w.littleEndian) { src in
                    for k in 0..<4 { bad[off + k] = src[k] }
                }
                Self.checkBuilding(Data(bad))
            }
        }

        // 3. Seeded byte flips across the entire b3dm file.
        for _ in 0..<300 {
            var bad = good
            let flips = Int.random(in: 1...8, using: &rng)
            for _ in 0..<flips {
                let at = Int.random(in: 0..<bad.count, using: &rng)
                bad[at] ^= UInt8.random(in: 1...255, using: &rng)
            }
            Self.checkBuilding(Data(bad))
        }

        // 4. Hostile JSON/glTF structures (huge bufferView offsets/lengths, integer overflows, malformed escapes).
        func wrapB3DM(ft: String = #"{"RTC_CENTER":[4300000,600000,4600000]}"#, bt: String = "{}", gltf: String, bin: [UInt8] = []) -> Data {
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
        for g in hostileGLTFs { Self.checkBuilding(wrapB3DM(gltf: g, bin: [0x44, 0x52, 0x41, 0x43, 0x4f, 2, 2, 1, 1, 0, 0, 0])) }
        Self.checkBuilding(wrapB3DM(ft: #"{"RTC_CENTER":[1e300,1e300,1e300]}"#, gltf: "{}"))
        Self.checkBuilding(wrapB3DM(bt: #"{"gml:id":["\uD800\u12","#, gltf: "{}"))
    }
}
