// LOGIC_TEST
import CryptoKit
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// Memory safety, bounds checks, and bit-exact regression tests for `VectorTile` and `GroundDrawing`.
@MainActor struct GroundDecodeSafetyTests {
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
        let data = try RepoFiles.data("ios/Santiago/Resources/Data/Map/\(dark ? "ground-dark" : "ground-light").json")
        return try GroundStyle(data).world(dark: dark)
    }

    private static func sha256(_ ptr: UnsafeRawPointer, count: Int) -> String {
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: ptr), count: count, deallocator: .none)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: 1. Targeted bounds-check & hostile-input tests (each turns red if its guard is removed)

    /// Guard: `rep <= maxPtsLeft` before `reserveCapacity` in `VectorTile.feature`.
    @Test func hugeMoveToAndLineToRepetitionThrowsWithoutAllocating() {
        for command: UInt64 in [1, 2] {
            for rep: UInt64 in [1_000_000, 100_000_000, UInt64(Int32.max)] {
                let geom = varint((rep << 3) | command) + [0, 0, 0, 0]
                let feat = [0x18, 2] + lenField(4, geom)
                let layer = lenField(1, Array("transportation".utf8)) + lenField(2, feat)
                let data = wrapLayer(layer)
                do {
                    _ = try VectorTile(data)
                    Issue.record("Expected damaged for command=\(command) rep=\(rep)")
                } catch VectorTile.Failure.damaged {
                    // Expected
                } catch {
                    Issue.record("Unexpected error: \(error)")
                }
            }
        }
        // Invalid geometry command (e.g. 0, 3, 4, 5, 6) must also throw.
        for badCmd: UInt64 in [0, 3, 4, 5, 6] {
            let geom = varint((1 << 3) | badCmd) + [0, 0]
            let feat = [0x18, 2] + lenField(4, geom)
            let layer = lenField(1, Array("transportation".utf8)) + lenField(2, feat)
            do {
                _ = try VectorTile(wrapLayer(layer))
                Issue.record("Expected damaged for badCmd=\(badCmd)")
            } catch VectorTile.Failure.damaged {} catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    /// Guard: `n <= UInt64(end - p)` in `Reader.bytes()` at every nesting level.
    @Test func oversizedLengthFieldsThrowCleanly() {
        let hugeLen: [UInt8] = [0xff, 0xff, 0xff, 0xff, 0x0f] // ~4 GB
        let maxLen: [UInt8] = [0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0x01] // UInt64.max
        let cases: [[UInt8]] = [
            // Top-level layer length exceeds buffer
            varint((3 << 3) | 2) + hugeLen + [1, 2, 3],
            varint((3 << 3) | 2) + maxLen + [1, 2, 3],
            // Layer name length exceeds layer slice
            lenField(3, varint((1 << 3) | 2) + hugeLen + [0x61]),
            // Feature length exceeds layer slice
            lenField(3, lenField(1, Array("water".utf8)) + varint((2 << 3) | 2) + hugeLen),
            // Value length exceeds layer slice
            lenField(3, lenField(1, Array("water".utf8)) + varint((4 << 3) | 2) + hugeLen),
            // Geometry length exceeds feature slice
            lenField(3, lenField(1, Array("water".utf8)) + lenField(2, [0x18, 2] + varint((4 << 3) | 2) + hugeLen)),
            // Tags length exceeds feature slice
            lenField(3, lenField(1, Array("water".utf8)) + lenField(2, varint((2 << 3) | 2) + hugeLen + [0x18, 2])),
            // String inside Value exceeds value slice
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
            if idx < 4 {
                do {
                    _ = try VectorTile.only(["water"], of: d)
                    Issue.record("Expected damaged in VectorTile.only for case \(idx)")
                } catch VectorTile.Failure.damaged {} catch {
                    Issue.record("Unexpected error in only for case \(idx): \(error)")
                }
            }
        }
    }

    /// Guard: `Reader.numberSlow` (< 64-bit shift), `fixed32` (>= 4 bytes), `fixed64` (>= 8 bytes), and `skip` wire types.
    @Test func truncatedVarintsFixedValuesAndBadWireTypesThrow() {
        // 16 continuation bytes -> unterminated varint (> 64 bits)
        let badVarint = Data([UInt8](repeating: 0x80, count: 16))
        #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(badVarint) }
        #expect(throws: VectorTile.Failure.self) { _ = try VectorTile.only(["water"], of: badVarint) }

        // Truncated fixed32 (field 2, wire 5) in Value
        for len in 0..<4 {
            let val = [UInt8((2 << 3) | 5)] + [UInt8](repeating: 0x41, count: len)
            let d = wrapLayer(lenField(1, Array("water".utf8)) + lenField(4, val))
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(d) }
        }
        // Truncated fixed64 (field 3, wire 1) in Value
        for len in 0..<8 {
            let val = [UInt8((3 << 3) | 1)] + [UInt8](repeating: 0x41, count: len)
            let d = wrapLayer(lenField(1, Array("water".utf8)) + lenField(4, val))
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(d) }
        }
        // Unknown wire types (3, 4, 6, 7) in skip()
        for wire: UInt8 in [3, 4, 6, 7] {
            let d = wrapLayer(lenField(1, Array("water".utf8)) + [(9 << 3) | wire, 0])
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(d) }
            #expect(throws: VectorTile.Failure.self) { _ = try VectorTile.only(["water"], of: d) }
        }
        // Truncated geometry zigzag inside LineTo
        let geom = varint((1 << 3) | 1) + zig(1) + zig(2) + varint((1 << 3) | 2) + [0x80, 0x80]
        let feat = [0x18, 2] + lenField(4, geom)
        let d = wrapLayer(lenField(1, Array("water".utf8)) + lenField(2, feat))
        #expect(throws: VectorTile.Failure.self) { _ = try VectorTile(d) }
    }

    /// Repeated packed `tags` subfields and protobuf last-value-wins layer `name` in both `init` and `only`.
    @Test func repeatedPackedTagsAndLastValueWinsLayerName() throws {
        // Two separate (2, 2) packed tag fields on one feature: [0, 0] and [1, 1]
        let geom = varint((1 << 3) | 1) + zig(10) + zig(20) + varint((1 << 3) | 2) + zig(5) + zig(5)
        let feat = lenField(2, [0, 0]) + lenField(2, [1, 1]) + [0x18, 2] + lenField(4, geom)
        let layerBody = lenField(1, Array("ignored".utf8))
            + lenField(2, feat)
            + lenField(3, Array("class".utf8))
            + lenField(3, Array("layer".utf8))
            + lenField(4, lenField(1, Array("motorway".utf8)))
            + lenField(4, [0x20, 2])
            + lenField(1, Array("transportation".utf8)) // last-value-wins overrides "ignored"
        let tile = wrapLayer(layerBody)

        let kept = try VectorTile.only(["transportation"], of: tile)
        #expect(!kept.isEmpty)
        let dropped = try VectorTile.only(["ignored"], of: tile)
        #expect(dropped.isEmpty)

        let parsed = try VectorTile(tile, names: ["transportation"])
        let l = try #require(parsed.layers["transportation"])
        #expect(l.features.count == 1)
        #expect(l.value(l.features[0], "class") == .text("motorway"))
        #expect(l.value(l.features[0], "layer") == .number(2))

        // Unnamed layer: empty name ""
        let unnamed = wrapLayer(lenField(2, feat))
        #expect(try VectorTile.only([""], of: unnamed).count == unnamed.count)
        #expect(try VectorTile.only(["water"], of: unnamed).isEmpty)
    }

    /// Extreme Int32 coordinates, extent=0, out-of-range tag indices, NaN/Inf values, and duplicate value pools.
    @Test func extremeCoordinatesAndHostileAttributesDrawSafely() async throws {
        let geom = varint((1 << 3) | 1) + zig(Int32.max) + zig(Int32.min)
            + varint((2 << 3) | 2) + zig(Int32.max) + zig(Int32.min) + zig(-100) + zig(100)
        // Tag points to out-of-range value index 99999, plus duplicate key, plus valid NaN double value
        let feat = lenField(2, [0, 0x9f, 0x8d, 0x06, 1, 0, 2, 1]) + [0x18, 2] + lenField(4, geom)
        let nanBits = Double.nan.bitPattern
        var nanVal: [UInt8] = [UInt8((3 << 3) | 1)]
        for s in 0..<8 { nanVal.append(UInt8(truncatingIfNeeded: nanBits >> (s * 8))) }
        let infBits = Double.infinity.bitPattern
        var infVal: [UInt8] = [UInt8((3 << 3) | 1)]
        for s in 0..<8 { infVal.append(UInt8(truncatingIfNeeded: infBits >> (s * 8))) }
        let layerBody = lenField(1, Array("transportation".utf8))
            + lenField(2, feat)
            + lenField(3, Array("class".utf8))
            + lenField(3, Array("ele".utf8))
            + lenField(3, Array("weight".utf8))
            + lenField(4, nanVal)
            + lenField(4, infVal)
            + lenField(4, lenField(1, Array("bridge".utf8)))
            + lenField(4, lenField(1, Array("bridge".utf8))) // duplicate value entry
            + [0x28, 0] // extent = 0 -> must clamp to 1
        let data = wrapLayer(layerBody)
        let parsed = try VectorTile(data)
        let l = try #require(parsed.layers["transportation"])
        #expect(l.extent == 1)
        #expect(l.features.count == 1)
        #expect(l.value(l.features[0], "class") == .none)

        let style = try Self.realStyle(false)
        let page = TileKey(17, 68642, 45898)
        let decoded = try VectorSource(name: "base").decode(data, page)
        let blob = try #require(decoded)
        let size = GroundPages.full * GroundPages.full * 4
        let raw = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16)
        defer { raw.deallocate() }
        let mem = GroundMaker.Memory(to: raw)
        let drawer = GroundDrawing([false: style])
        _ = await drawer.map(page, dark: false, base: blob, relief: nil, mem)
        // Also test unaligned pointer path for photos() / clear()
        await drawer.clear()
        let unaligned = UnsafeMutableRawPointer.allocate(byteCount: size + 8, alignment: 16)
        defer { unaligned.deallocate() }
        let off4 = unaligned.advanced(by: 4)
        _ = await GroundDrawing.photos([], GroundMaker.Memory(to: off4))
        let px = off4.bindMemory(to: UInt32.self, capacity: GroundPages.full * GroundPages.full)
        #expect((px[0] & 0xff00_0000) == 0)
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
        for len in 0...good.count {
            let cut = Data(good.prefix(len))
            _ = try? VectorTile.only(["transportation"], of: cut)
            _ = try? VectorTile(cut)
        }

        // 2. Seeded byte flips + header length blasts + random inputs
        var rng = SplitMix64(state: 0x51a7_c0de_2026_0002)
        for _ in 0..<250 {
            var mut = good
            let flips = Int(rng.next() % 4) + 1
            for _ in 0..<flips {
                let idx = Int(rng.next() % UInt64(mut.count))
                mut[idx] ^= UInt8(truncatingIfNeeded: (rng.next() & 0xff) | 1)
            }
            _ = try? VectorTile.only(["transportation", "water"], of: mut)
            if let vt = try? VectorTile(mut), !vt.layers.isEmpty,
               let blob = try? VectorSource(name: "base").decode(mut, page) {
                _ = await drawer.map(page, dark: false, base: blob, relief: nil, mem)
            }
        }

        // 3. Random noise blobs
        for len in [0, 1, 2, 7, 16, 64, 256, 1024] {
            var bytes = [UInt8](repeating: 0, count: len)
            for i in 0..<len { bytes[i] = UInt8(truncatingIfNeeded: rng.next()) }
            let noise = Data(bytes)
            _ = try? VectorTile.only(["transportation"], of: noise)
            _ = try? VectorTile(noise)
        }

        // 4. Real swisstopo tile fixture: cuts + seeded byte flips
        let real = try RepoFiles.data("tools/fixtures/swisstopo-vt-14-8551-5789.pbf")
        #expect(real.count > 128)
        let step = max(1, real.count / 64)
        for len in stride(from: 0, to: real.count, by: step) {
            let cut = Data(real.prefix(len))
            _ = try? VectorTile.only(["transportation", "building", "water"], of: cut)
            _ = try? VectorTile(cut, names: ["transportation", "building", "water"])
        }
        for _ in 0..<64 {
            var mut = real
            let idx = Int(rng.next() % UInt64(mut.count))
            mut[idx] ^= UInt8(truncatingIfNeeded: (rng.next() & 0xff) | 1)
            _ = try? VectorTile.only(["transportation", "water"], of: mut)
            _ = try? VectorTile(mut, names: ["transportation", "water"])
        }
    }

    // MARK: 2. Bit-exact regression hashes against unmodified native-ios-dev (eff796a18)

    /// Exact SHA-256 hashes of `VectorTile.only` and rendered ground pages (light & dark, with & without
    /// real `bridges.bin`) produced by unmodified `native-ios-dev` (`eff796a18`) on `14-8551-5789.pbf`.
    /// Also verifies shared-actor reuse across light/dark and decks/no-decks produces identical bits.
    @Test func matchesBaselineRealPageHashes() async throws {
        let raw = try RepoFiles.data("tools/fixtures/swisstopo-vt-14-8551-5789.pbf")
        let lightStyle = try Self.realStyle(false)
        let darkStyle = try Self.realStyle(true)
        let bridgeData = try RepoFiles.data("ios/Santiago/Resources/Data/Map/bridges.bin")
        let decks = BridgeIndex(try #require(BridgeFile(bridgeData)))

        let stripped = try VectorTile.only(lightStyle.names.union(darkStyle.names), of: raw)
        #expect(stripped.count == 71_517)
        let strippedSha = SHA256.hash(data: stripped).map { String(format: "%02x", $0) }.joined()
        #expect(strippedSha == "598cf3107c6c1b57a9c21b509df199b3e69ccbf62fbfdf687bd019bdb0efd8a1")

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
        // Re-draw no-decks after decks on the same cached Read to verify takes/boundPaint isolation.
        let h17LightNoAgain = await drawHash(z17, dark: false, decks: nil)

        #expect(h14Light == "e2848928869ead6775258eb5b8ff078a9939ea4a93997e6a1c91a45e382a26f2")
        #expect(h14Dark == "a20e6b1c6a2c13e258f010117d72b5d261beea114c9e5f3a33c153487698c63c")
        #expect(h17LightNo == "f1b67e2e2d7d6b609dd47eb9ff2d43f2e5188e0d7532be2e52bf4276c74525c5")
        #expect(h17LightYes == "6881dafa53d7873acfb94be6c1fe09297e2ab77eee9a8b3527163339b188ce0a")
        #expect(h17DarkNo == "5b8585788356a318881c4f26b5343f220751da9518cbe2d5f6de0b3df36fba42")
        #expect(h17DarkYes == "3c0c20586090c8f536671371a0031399f7b6b56b7e1a2669f135dc2d90f388d9")
        #expect(h17LightNo != h17LightYes)
        #expect(h17DarkNo != h17DarkYes)
        #expect(h17LightNoAgain == h17LightNo)
    }
}
