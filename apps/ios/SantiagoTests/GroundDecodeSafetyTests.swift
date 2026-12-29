// LOGIC_TEST
import CryptoKit
import CoreLocation
import Foundation
import ImageIO
import simd
import Testing
@testable import Santiago

/// Memory safety, bounds checks, and rule-equivalence tests for `VectorTile` and `GroundDrawing`.
@MainActor struct GroundDecodeSafetyTests {
    /// MapLibre has WebKit read each credit of a style's sources on the main thread, for pictures that show none: the app stood still for it.
    @Test func noSourceOfAStyleCarriesACredit() throws {
        for name in ["ground-light", "ground-dark", "ground-kept", "ground-satellite"] {
            let data = try Data(contentsOf: RepoFiles.root
                .appending(path: "apps/ios/Santiago/Resources/Data/Map/\(name).json"))
            let sources =
                try #require((JSONSerialization
                        .jsonObject(with: data) as? [String: Any])?["sources"] as? [String: [String: Any]])
            #expect(!sources.isEmpty)
            for (id, s) in sources { #expect(s["attribution"] == nil, "\(name) \(id)") }
        }
    }

    // MARK: Protobuf builders for hostile inputs

    private func varint(_ v: UInt64) -> [UInt8] {
        var v = v, out: [UInt8] = []
        repeat {
            out.append(UInt8(v & 0x7f) | (v > 0x7f ? 0x80 : 0))
            v >>= 7
        } while v > 0
        return out
    }

    private func lenField(_ field: UInt64, _ payload: [UInt8]) -> [UInt8] {
        varint((field << 3) | 2) + varint(UInt64(payload.count)) + payload
    }

    private func zig(_ v: Int32) -> [UInt8] {
        let u = UInt32(bitPattern: (v << 1) ^ (v >> 31))
        return varint(UInt64(u))
    }

    private func wrapLayer(_ body: [UInt8]) -> Data {
        Data(lenField(3, body))
    }

    /// Deterministic PRNG so fuzz tests reproduce identically across runs.
    private struct SplitMix64 {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9e37_79b9_7f4a_7c15
            var z = state
            z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
            z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
            return z ^ (z >> 31)
        }
    }

    private static func realStyle(_ dark: Bool) throws -> GroundStyle {
        let data = try RepoFiles
            .data("apps/ios/Santiago/Resources/Data/Map/\(dark ? "ground-dark" : "ground-light").json")
        return try GroundStyle(data).world(dark: dark)
    }

    private static func sha256(_ ptr: UnsafeRawPointer, count: Int) -> String {
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr), count: count, deallocator: .none)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 1. Targeted bounds-check & hostile-input tests (each turns red if its guard is removed)

    /// Guard: `c >> 3 <= UInt64(shape.count)` bounds MoveTo/LineTo loops in `VectorTile.feature`.
    @Test func hugeMoveToAndLineToRepetitionThrowsWithoutAllocating() {
        for command: UInt64 in [1, 2] {
            for rep: UInt64 in [1_000_000, 100_000_000, UInt64(Int32.max)] {
                let geom = varint((rep << 3) | command) + [0, 0, 0, 0]
                let feat = [0x18, 2] + lenField(4, geom)
                let layer = lenField(1, Array("transportation".utf8)) + lenField(2, feat)
                let data = wrapLayer(layer)
                #expect(throws: VectorTile.Failure.damaged) { _ = try VectorTile(data) }
                #expect(throws: VectorTile.Failure.damaged) { _ = try VectorTile.only(["transportation"], of: data) }
            }
        }
        // Invalid geometry command (e.g. 0, 3, 4, 5, 6) must also throw in both init and only.
        for badCmd: UInt64 in [0, 3, 4, 5, 6] {
            let geom = varint((1 << 3) | badCmd) + [0, 0]
            let feat = [0x18, 2] + lenField(4, geom)
            let layer = lenField(1, Array("transportation".utf8)) + lenField(2, feat)
            let data = wrapLayer(layer)
            #expect(throws: VectorTile.Failure.damaged) { _ = try VectorTile(data) }
            #expect(throws: VectorTile.Failure.damaged) { _ = try VectorTile.only(["transportation"], of: data) }
        }
    }

    /// Guard: `n <= UInt64(b.endIndex - at)` in `Reader.bytes()` at every nesting level, in both `init` and `only`.
    @Test func oversizedLengthFieldsThrowCleanly() {
        let hugeLen: [UInt8] = [0xff, 0xff, 0xff, 0xff, 0x0f] // ~4 GB
        let maxLen: [UInt8] = [0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01] // UInt64.max
        let cases: [[UInt8]] = [
            // 0-1. Top-level layer length exceeds buffer
            varint((3 << 3) | 2) + hugeLen + [1, 2, 3],
            varint((3 << 3) | 2) + maxLen + [1, 2, 3],
            // 2. Layer name length exceeds layer slice
            lenField(3, varint((1 << 3) | 2) + hugeLen + [0x61]),
            // 3. Feature length exceeds layer slice
            lenField(3, lenField(1, Array("water".utf8)) + varint((2 << 3) | 2) + hugeLen),
            // 4. Value length exceeds layer slice
            lenField(3, lenField(1, Array("water".utf8)) + varint((4 << 3) | 2) + hugeLen),
            // 5. Geometry length exceeds feature slice
            lenField(3, lenField(1, Array("water".utf8)) + lenField(2, [0x18, 2] + varint((4 << 3) | 2) + hugeLen)),
            // 6. Tags length exceeds feature slice
            lenField(3, lenField(1, Array("water".utf8)) + lenField(2, varint((2 << 3) | 2) + hugeLen + [0x18, 2])),
            // 7. String inside Value exceeds value slice
            lenField(3, lenField(1, Array("water".utf8)) + lenField(4, varint((1 << 3) | 2) + hugeLen)),
        ]
        for (idx, bytes) in cases.enumerated() {
            let d = Data(bytes)
            do {
                _ = try VectorTile(d)
                Issue.record("Expected damaged for oversized case \(idx)")
            } catch VectorTile.Failure.damaged {} catch {
                Issue.record("Unexpected error for case \(idx): \(error)")
            }
            do {
                _ = try VectorTile.only(["water"], of: d)
                Issue.record("Expected damaged in VectorTile.only for case \(idx)")
            } catch VectorTile.Failure.damaged {} catch {
                Issue.record("Unexpected error in only for case \(idx): \(error)")
            }
        }
    }

    /// Guard: `Reader.number()` (< 64-bit shift), `fixed(4)`, `fixed(8)`, and `skip` wire types.
    @Test func truncatedVarintsFixedValuesAndBadWireTypesThrow() {
        // 16 continuation bytes -> unterminated varint (> 64 bits)
        let badVarint = Data([UInt8](repeating: 0x80, count: 16))
        #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(badVarint) }
        #expect(throws: VectorTile.Failure.self) { _ = try VectorTile.only(["water"], of: badVarint) }

        // Truncated fixed32 (field 2, wire 5) in Value
        for len in 0 ..< 4 {
            let val = [UInt8((2 << 3) | 5)] + [UInt8](repeating: 0x41, count: len)
            let d = wrapLayer(lenField(1, Array("water".utf8)) + lenField(4, val))
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(d) }
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile.only(["water"], of: d) }
        }
        // Truncated fixed64 (field 3, wire 1) in Value
        for len in 0 ..< 8 {
            let val = [UInt8((3 << 3) | 1)] + [UInt8](repeating: 0x41, count: len)
            let d = wrapLayer(lenField(1, Array("water".utf8)) + lenField(4, val))
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(d) }
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile.only(["water"], of: d) }
        }
        // Unknown wire types (3, 4, 6, 7) in skip()
        for wire: UInt8 in [3, 4, 6, 7] {
            let d = wrapLayer(lenField(1, Array("water".utf8)) + [(9 << 3) | wire, 0])
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(d) }
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile.only(["water"], of: d) }
        }
        // Truncated geometry zigzag inside LineTo — rejected by both init and only for kept layers,
        // while an unwanted layer with damaged inner geometry is still skipped by name.
        let badGeom = varint((1 << 3) | 1) + zig(1) + zig(2) + varint((1 << 3) | 2) + [0x80, 0x80]
        let badFeat = [0x18, 2] + lenField(4, badGeom)
        let d = wrapLayer(lenField(1, Array("water".utf8)) + lenField(2, badFeat))
        #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(d) }
        #expect(throws: VectorTile.Failure.self) { _ = try VectorTile.only(["water"], of: d) }
        #expect((try? VectorTile.only(["other"], of: d))?.isEmpty == true)
    }

    /// Repeated packed `tags` subfields in both `init` and `only`.
    @Test func repeatedPackedTagsAreMerged() throws {
        // Two separate (2, 2) packed tag fields on one feature: [0, 0] and [1, 1]
        let geom = varint((1 << 3) | 1) + zig(10) + zig(20) + varint((1 << 3) | 2) + zig(5) + zig(5)
        let feat = lenField(2, [0, 0]) + lenField(2, [1, 1]) + [0x18, 2] + lenField(4, geom)
        let layerBody = lenField(1, Array("transportation".utf8))
            + lenField(2, feat)
            + lenField(3, Array("class".utf8))
            + lenField(3, Array("layer".utf8))
            + lenField(4, lenField(1, Array("motorway".utf8)))
            + lenField(4, [0x20, 2])
        let tile = wrapLayer(layerBody)

        let kept = try VectorTile.only(["transportation"], of: tile)
        #expect(!kept.isEmpty)
        let dropped = try VectorTile.only(["water"], of: tile)
        #expect(dropped.isEmpty)

        let parsed = try VectorTile(tile, names: ["transportation"])
        let l = try #require(parsed.layers["transportation"])
        #expect(l.features.count == 1)
        #expect(l.value(l.features[0], "class") == .text("motorway"))
        #expect(l.value(l.features[0], "layer") == .number(2))
    }

    /// Extreme Int32 coordinates (including `Int32.min` delta on a straight-segment `building` polygon),
    /// `extent = 0`, out-of-range tag indices, many `LineTo(1)` steps, many NaN values, and duplicate value pools.
    @Test func extremeCoordinatesAndHostileAttributesDrawSafely() async throws {
        // 1. Transportation line with extreme Int32 coords, out-of-range tag index, NaN/Inf, duplicate values, extent=0
        let geom = varint((1 << 3) | 1) + zig(Int32.max) + zig(Int32.min)
            + varint((2 << 3) | 2) + zig(Int32.max) + zig(Int32.min) + zig(-100) + zig(100)
        let feat = lenField(2, [0, 0x9f, 0x8d, 0x06, 1, 0, 2, 1]) + [0x18, 2] + lenField(4, geom)
        let nanBits = Double.nan.bitPattern
        var nanVal: [UInt8] = [UInt8((3 << 3) | 1)]
        for s in 0 ..< 8 { nanVal.append(UInt8(truncatingIfNeeded: nanBits >> (s * 8))) }
        let infBits = Double.infinity.bitPattern
        var infVal: [UInt8] = [UInt8((3 << 3) | 1)]
        for s in 0 ..< 8 { infVal.append(UInt8(truncatingIfNeeded: infBits >> (s * 8))) }
        var layerBody = lenField(1, Array("transportation".utf8))
            + lenField(2, feat)
            + lenField(3, Array("class".utf8))
            + lenField(3, Array("ele".utf8))
            + lenField(3, Array("weight".utf8))
            + lenField(4, nanVal)
            + lenField(4, infVal)
            + lenField(4, lenField(1, Array("bridge".utf8)))
            + lenField(4, lenField(1, Array("bridge".utf8))) // duplicate value entry
            + [0x28, 0] // extent = 0 -> must clamp to 1
        // Add many NaN values to ensure NaN pool handling is never quadratic.
        for _ in 0 ..< 256 { layerBody += lenField(4, nanVal) }

        // 2. Building polygon (bend == 0, straight-segment path): (0,0) -> (Int32.min,0) -> (5,5)
        //    Delta d.x == Int32.min at j == 1 (< upperBound - 1); traps if `abs(d.x)` is used instead of `d.x.magnitude`.
        let bldgGeom = varint((1 << 3) | 1) + zig(0) + zig(0)
            + varint((2 << 3) | 2) + zig(Int32.min) + zig(0) + zig(Int32.min &+ 5) + zig(5)
            + varint(15) // ClosePath
        let bldgFeat = [0x18, 3] + lenField(4, bldgGeom)
        // Also add a line with many separate LineTo(1) commands to ensure geometric growth (non-quadratic).
        var manyLineTo = varint((1 << 3) | 1) + zig(10) + zig(10)
        for _ in 0 ..< 500 { manyLineTo += varint((1 << 3) | 2) + zig(1) + zig(0) }
        let lineFeat = [0x18, 2] + lenField(4, manyLineTo)
        let bldgLayer = lenField(1, Array("building".utf8)) + lenField(2, bldgFeat) + lenField(2, lineFeat)

        let data = Data(lenField(3, layerBody) + lenField(3, bldgLayer))
        let parsed = try VectorTile(data)
        let l = try #require(parsed.layers["transportation"])
        #expect(l.extent == 1)
        #expect(l.features.count == 1)
        #expect(l.value(l.features[0], "class") == .none)
        let bl = try #require(parsed.layers["building"])
        #expect(bl.features.count == 2)
        #expect(bl.points[bl.lines[0]][1].x == Int32.min)

        let style = try Self.realStyle(false)
        // Page z15/0/0 has zoom ~13.915 (building minzoom=13, opacity=1.0) and corner (-8,-8), so (0,0)..(5,5) is on-page.
        let page = TileKey(15, 0, 0)
        let decoded = try VectorSource(name: "base").decode(data, page)
        let blob = try #require(decoded)
        let size = GroundPages.full * GroundPages.full * 4
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let mem = GroundMaker.Memory(to: raw)
        let drawer = GroundDrawing([false: style])
        _ = await drawer.map(page, dark: false, base: blob, relief: nil, mem)
        // Verify `clear()` and `photos()` clear the water alpha byte.
        await drawer.clear()
        _ = await GroundDrawing.photos([], mem)
        let px = raw.bindMemory(to: UInt32.self, capacity: GroundPages.full * GroundPages.full)
        #expect((px[0] & 0xff00_0000) == 0)
    }

    /// Lines and areas that go far beyond their tile, near by, where the decks of bridges are looked up under each of them: drawn, and nothing is found out there.
    @Test func farOffCoordinatesAreLookedUpSafely() async throws {
        let decks =
            BridgeIndex(try #require(BridgeFile(try RepoFiles
                    .data("apps/ios/Santiago/Resources/Data/Map/bridges.bin"))))
        // (one a bridge itself, one a road that may lie under a deck, one a bridge's area; all from a point on the page)
        let start = varint((1 << 3) | 1) + zig(2000) + zig(2000)
        let line = start + varint((1 << 3) | 2) + zig(120_000_000) + zig(0)
        let area = start + varint((2 << 3) | 2) + zig(1_000_000_000) + zig(0) + zig(0) + zig(100) + varint(15)
        for extent: UInt64 in [4096, 1] {
            var layer = lenField(1, Array("transportation".utf8))
            layer += lenField(2, lenField(2, [0, 0, 1, 1]) + [0x18, 2] + lenField(4, line))
            layer += lenField(2, lenField(2, [1, 1]) + [0x18, 2] + lenField(4, line))
            layer += lenField(2, lenField(2, [0, 0, 1, 1]) + [0x18, 3] + lenField(4, area))
            for key in ["brunnel", "class"] { layer += lenField(3, Array(key.utf8)) }
            for value in ["bridge", "motorway"] { layer += lenField(4, lenField(1, Array(value.utf8))) }
            layer += [5 << 3] + varint(extent)
            let decoded = try VectorSource(name: "base").decode(wrapLayer(layer), TileKey(14, 8551, 5789)),
                blob = try #require(decoded)
            let size = GroundPages.full * GroundPages.full * 4, raw = UnsafeMutableRawPointer.allocate(
                byteCount: size,
                alignment: 16
            )
            defer { raw.deallocate() }
            let drawer = GroundDrawing([false: try Self.realStyle(false)])
            _ = await drawer.map(
                TileKey(17, 8551 * 8 + 3, 5789 * 8 + 3),
                dark: false,
                decks: decks,
                base: blob,
                relief: nil,
                GroundMaker.Memory(to: raw)
            )
        }
    }

    /// An aerial picture is kept as it came, unless its head states a size no tile has: it would be unpacked to that.
    @Test func aPictureOfAnAbsurdSizeIsRefused() async throws {
        func picture(_ side: Int) throws -> Data {
            let c = try #require(CGContext(
                data: nil,
                width: side,
                height: side,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ))
            c.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.2, alpha: 1))
            c.fill(CGRect(x: 0, y: 0, width: side, height: side / 2))
            let image = try #require(c.makeImage()), out = NSMutableData(),
                to = try #require(CGImageDestinationCreateWithData(
                    out,
                    "public.jpeg" as CFString,
                    1,
                    nil
                ))
            CGImageDestinationAddImage(to, image, nil)
            #expect(CGImageDestinationFinalize(to))
            return out as Data
        }
        let key = TileKey(14, 8530, 5774), good = try picture(256)
        for data in [good, try picture(2048)] {
            let decoded = try PhotoSource().decode(data, key), blob = try #require(decoded)
            #expect(blob.array(0, as: UInt8.self) == [UInt8](data))
        }
        // (the head of a frame: its mark, a length, bits, height, width)
        let at = try #require(good.range(of: Data([0xff, 0xc0]))?.upperBound) + 3
        for (height, width) in [(65_500, 65_500), (256, 65_500), (65_500, 256), (2049, 256), (0, 256)] {
            var bad = good
            bad.replaceSubrange(
                at ..< at + 4,
                with: [UInt8(height >> 8), UInt8(height & 255), UInt8(width >> 8), UInt8(width & 255)]
            )
            #expect(throws: TileBlob.Failure.damaged, "\(width) × \(height)") { _ = try PhotoSource().decode(bad, key) }
        }
        #expect(throws: TileBlob.Failure.damaged) { _ = try PhotoSource().decode(Data([0xff, 0xd8]), key) }

        // A cached photo blob read from disk (from before the side limit existed) must also be refused before pixel decode.
        var bad = good
        bad.replaceSubrange(
            at ..< at + 4,
            with: [UInt8(65_500 >> 8), UInt8(65_500 & 255), UInt8(65_500 >> 8), UInt8(65_500 & 255)]
        )
        var wBad = TileBlob.Writer(); wBad.add([UInt8](bad))
        let badBlob = try wBad.blob()
        let size = GroundPages.full * GroundPages.full * 4
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let mem = GroundMaker.Memory(to: raw)
        _ = await GroundDrawing.photos([(badBlob, 0, 0)], mem)
        let px = raw.bindMemory(to: UInt32.self, capacity: GroundPages.full * GroundPages.full)
        let center = (GroundPages.margin + 64) * GroundPages.full + (GroundPages.margin + 64)
        #expect(px[center] == 0x00f4_f4f4, "cached oversized photo blob must not be decoded or drawn")
        // Confirm a valid 256×256 cached photo blob draws normally into the same slot.
        let goodBlob = try #require(try PhotoSource().decode(good, key))
        _ = await GroundDrawing.photos([(goodBlob, 0, 0)], mem)
        #expect(px[center] != 0x00f4_f4f4, "valid 256×256 cached photo blob must draw normally")
    }

    /// `VectorTile` must still decode completely even when called from a cancelled Task (`TileFeed` `always: true`).
    @Test func cancelledTaskStillDecodesCompleteVectorTile() async throws {
        let good = GroundStyleTests.tile()
        let ref = try VectorTile(good)
        let refOnly = try VectorTile.only(["transportation"], of: good)
        let task = Task<Void, Error> {
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(Task.isCancelled)
            let t = try VectorTile(good)
            let o = try VectorTile.only(["transportation"], of: good)
            #expect(t.layers.count == ref.layers.count)
            #expect(t.layers["transportation"]?.points == ref.layers["transportation"]?.points)
            #expect(o == refOnly)
        }
        try await task.value
    }

    /// Fuzzes `VectorTile`, `VectorTile.only`, and `GroundDrawing.map` with truncations, seeded byte flips,
    /// huge header lengths, and random noise — must throw or draw cleanly, never crash or trip ASan.
    @Test func fuzzedVectorTilesNeverCrash() async throws {
        let good = GroundStyleTests.tile()
        let style = try Self.realStyle(false)
        let drawer = GroundDrawing([false: style])
        let page = TileKey(16, 34321, 22949)
        let size = GroundPages.full * GroundPages.full * 4
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let mem = GroundMaker.Memory(to: raw)

        // 1. Every truncation length of valid tile
        for len in 0 ... good.count {
            let cut = Data(good.prefix(len))
            _ = try? VectorTile.only(["transportation"], of: cut)
            _ = try? VectorTile(cut)
        }

        // 2. Seeded byte flips + header length blasts + random inputs
        var rng = SplitMix64(state: 0x51a7_c0de_2026_0002)
        for _ in 0 ..< 250 {
            var mut = good
            let flips = Int(rng.next() % 4) + 1
            for _ in 0 ..< flips {
                let idx = Int(rng.next() % UInt64(mut.count))
                mut[idx] ^= UInt8(truncatingIfNeeded: (rng.next() & 0xff) | 1)
            }
            _ = try? VectorTile.only(["transportation", "water"], of: mut)
            if let vt = try? VectorTile(mut), !vt.layers.isEmpty,
               let blob = try? VectorSource(name: "base").decode(mut, page)
            {
                _ = await drawer.map(page, dark: false, base: blob, relief: nil, mem)
            }
        }

        // 3. Random noise blobs
        for len in [0, 1, 2, 7, 16, 64, 256, 1024] {
            var bytes = [UInt8](repeating: 0, count: len)
            for i in 0 ..< len { bytes[i] = UInt8(truncatingIfNeeded: rng.next()) }
            let noise = Data(bytes)
            _ = try? VectorTile.only(["transportation"], of: noise)
            _ = try? VectorTile(noise)
        }

        // 4. Real swisstopo tile fixture: cuts + seeded byte flips
        let real = try RepoFiles.data("shared/fixtures/swisstopo-vt-14-8551-5789.pbf")
        #expect(real.count > 128)
        let step = max(1, real.count / 64)
        for len in stride(from: 0, to: real.count, by: step) {
            let cut = Data(real.prefix(len))
            _ = try? VectorTile.only(["transportation", "building", "water"], of: cut)
            _ = try? VectorTile(cut, names: ["transportation", "building", "water"])
        }
        for _ in 0 ..< 64 {
            var mut = real
            let idx = Int(rng.next() % UInt64(mut.count))
            mut[idx] ^= UInt8(truncatingIfNeeded: (rng.next() & 0xff) | 1)
            _ = try? VectorTile.only(["transportation", "water"], of: mut)
            _ = try? VectorTile(mut, names: ["transportation", "water"])
        }
    }

    // MARK: 2. Deterministic VectorTile.only hash, deck isolation, and rule-memo equivalence

    /// Verifies `VectorTile.only` produces the exact unmodified `native-ios-dev` byte stream on a fixed layer list,
    /// that bridge decks visibly alter the near page in both light and dark modes, and that shared-actor reuse is deterministic.
    @Test func vectorTileOnlyHashAndDeckIsolation() async throws {
        let raw = try RepoFiles.data("shared/fixtures/swisstopo-vt-14-8551-5789.pbf")
        let fixedLayers: Set<String> = [
            "aeroway", "boundary", "building", "building_ln", "construct", "contour_line",
            "hachure", "landcover", "landuse", "park", "scree", "transportation", "water", "waterway",
        ]
        let stripped = try VectorTile.only(fixedLayers, of: raw)
        #expect(stripped.count == 71_517)
        let strippedSha = SHA256.hash(data: stripped).map { String(format: "%02x", $0) }.joined()
        #expect(strippedSha == "598cf3107c6c1b57a9c21b509df199b3e69ccbf62fbfdf687bd019bdb0efd8a1")

        let lightStyle = try Self.realStyle(false)
        let darkStyle = try Self.realStyle(true)
        let bridgeData = try RepoFiles.data("apps/ios/Santiago/Resources/Data/Map/bridges.bin")
        let decks = BridgeIndex(try #require(BridgeFile(bridgeData)))
        let decoded = try VectorSource(name: "base").decode(raw, TileKey(14, 8551, 5789))
        let blob = try #require(decoded)
        let drawer = GroundDrawing([false: lightStyle, true: darkStyle])
        let pxBytes = GroundPages.full * GroundPages.full * 4
        let rawBuf = UnsafeMutableRawPointer.allocate(byteCount: pxBytes, alignment: 16)
        defer { rawBuf.deallocate() }
        let mem = GroundMaker.Memory(to: rawBuf)

        func drawHash(_ key: TileKey, dark: Bool, decks: BridgeIndex?) async -> String {
            memset(rawBuf, 0, pxBytes)
            _ = await drawer.map(key, dark: dark, decks: decks, base: blob, relief: nil, mem)
            return Self.sha256(rawBuf, count: pxBytes)
        }

        let z14 = TileKey(14, 8551, 5789)
        let z17 = TileKey(17, 68409, 46318)
        let h14Light = await drawHash(z14, dark: false, decks: nil)
        let h14Dark = await drawHash(z14, dark: true, decks: nil)
        let h17LightNo = await drawHash(z17, dark: false, decks: nil)
        let h17LightYes = await drawHash(z17, dark: false, decks: decks)
        let h17DarkNo = await drawHash(z17, dark: true, decks: nil)
        let h17DarkYes = await drawHash(z17, dark: true, decks: decks)
        let h17LightNoAgain = await drawHash(z17, dark: false, decks: nil)

        #expect(h14Light != h14Dark)
        #expect(h17LightNo != h17LightYes)
        #expect(h17DarkNo != h17DarkYes)
        #expect(h17LightNoAgain == h17LightNo)
    }

    /// Compares memoized rule evaluation (`GroundDrawing.RuleMemo` for every individual rule and combined `RawPaint`)
    /// against direct `GroundStyle.Rule.value` on every layer and feature of the real swisstopo fixture across light/dark,
    /// multiple zooms, and `isOpen = false / true`, naming the exact rule if anything differs.
    @Test func memoizedRulesMatchReferenceInterpreter() throws {
        let raw = try RepoFiles.data("shared/fixtures/swisstopo-vt-14-8551-5789.pbf")
        let tile = try VectorTile(raw)
        let styles = [(false, try Self.realStyle(false)), (true, try Self.realStyle(true))]
        let zooms = [
            12.0,
            13.5,
            14.0 - GroundDrawing.below,
            15.0 - GroundDrawing.below,
            16.0 - GroundDrawing.below,
            17.0 - GroundDrawing.below,
            18.0 - GroundDrawing.below
        ]

        var checked = 0
        for (dark, style) in styles {
            for zoom in zooms {
                for isOpen in [false, true] {
                    for l in style.layers where zoom >= l.least && zoom < l.most {
                        guard let layer = tile.layers[l.from], !layer.features.isEmpty else { continue }
                        let namedRules: [(String, GroundStyle.Rule)] = [
                            l.filter.map { ("filter", $0) },
                            ("colour", l.colour),
                            ("opacity", l.opacity),
                            !l.isArea ? ("width", l.width) : nil,
                            !l.isArea ? ("blur", l.blur) : nil,
                            !l.isArea ? l.dash.map { ("dash", $0) } : nil,
                            !l.isArea ? l.metres.map { ("metres", $0) } : nil,
                            !l.isArea ? l.round?.filter.map { ("round.filter", $0) } : nil,
                            !l.isArea ? l.round.map { ("round.width", $0.width) } : nil,
                        ].compactMap { $0 }

                        let memos = namedRules.map { (
                            $0.0,
                            $0.1,
                            GroundDrawing.RuleMemo<MapValue>(rules: [$0.1], zoom: zoom, layer: layer, isOpen: isOpen)
                        ) }
                        let paintMemo = GroundDrawing.RuleMemo<GroundDrawing.RawPaint>(
                            rules: GroundDrawing.paintRules(l),
                            zoom: zoom,
                            layer: layer,
                            isOpen: isOpen
                        )

                        layer.tags.withUnsafeBufferPointer { tagsBuf in
                            let tagsP = tagsBuf.baseAddress, tagsCount = tagsBuf.count, valCount = layer.values.count
                            for (fi, f) in layer.features.enumerated() {
                                let ok = f.tags.lowerBound >= 0 && f.tags.upperBound <= tagsCount && f.tags
                                    .lowerBound <= f.tags.upperBound
                                let lo = ok ? f.tags.lowerBound : 0, hi = ok ? f.tags.upperBound : 0
                                let scene = GroundStyle.Scene(zoom: zoom, layer: layer, feature: f, isOpen: isOpen)

                                for (ruleName, rule, memo) in memos {
                                    let got = memo
                                        .get(f, tagsP: tagsP, tLo: lo, tHi: hi, valCount: valCount) { rule.value(scene)
                                        }
                                    let want = rule.value(scene)
                                    if got != want {
                                        Issue
                                            .record(
                                                "Mismatch in \(dark ? "dark" : "light") z=\(zoom) isOpen=\(isOpen) layer=\(l.name) rule=\(ruleName) feat=\(fi): got=\(got) want=\(want)"
                                            )
                                        return
                                    }
                                    checked += 1
                                }

                                let gotPaint = paintMemo
                                    .get(f, tagsP: tagsP, tLo: lo, tHi: hi, valCount: valCount) {
                                        GroundDrawing.evalRawPaint(
                                            l,
                                            scene
                                        )
                                    }
                                let wantPaint = GroundDrawing.evalRawPaint(l, scene)
                                if gotPaint != wantPaint {
                                    Issue
                                        .record(
                                            "RawPaint mismatch in \(dark ? "dark" : "light") z=\(zoom) isOpen=\(isOpen) layer=\(l.name) feat=\(fi): got=\(gotPaint) want=\(wantPaint)"
                                        )
                                    return
                                }
                            }
                        }
                    }
                }
            }
        }
        #expect(checked > 50_000)
    }
}
