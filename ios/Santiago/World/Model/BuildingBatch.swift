import CoreLocation
import Foundation
import simd

/// Pure geometry merger that combines neighbouring settled building cells (8×8 grid = ~960 × 880 m) at coarse LODs
/// (`.middle`, `.far`, `.block`) into a single draw call, cutting zoom ≤ 14 city draw counts from ~1,000 to well under 300
/// with identical appearance.
nonisolated enum BuildingBatch {
    /// Grid shift: `1 << 3 = 8` cells per side (up to 64 neighbouring cells per super-cell; ±480 m fits easily inside Int16 ±3,276 m).
    static let shift = 3

    struct Key: Hashable, Sendable {
        var gridLevel: Int32
        var x: Int32
        var y: Int32
        var lod: UInt8
    }

    @inline(__always) static func less(_ a: TileKey, _ b: TileKey) -> Bool {
        a.level != b.level ? a.level < b.level : a.x != b.x ? a.x < b.x : a.y < b.y
    }

    @inline(__always) static func isBatchable(_ lod: BuildingLevel) -> Bool {
        lod != .near
    }

    @inline(__always) static func key(for cellKey: TileKey, lod: BuildingLevel) -> Key {
        Key(gridLevel: Int32(cellKey.level), x: Int32(cellKey.x) >> shift, y: Int32(cellKey.y) >> shift, lod: UInt8(lod.rawValue))
    }

    /// Snapshot of one cell's raw bytes for a single LOD, safe to pass off the main thread.
    struct CellInput: Sendable {
        let cellKey: TileKey
        let frame: LocalFrame
        let level: Double
        let low: Float
        let high: Float
        let reach: SIMD2<Float>
        let parts: [BuildingMesh.Part]
        /// Raw slice data starting at each block's base for this cell.
        let verticesData: Data
        let infosData: Data
        let indicesData: Data
    }

    /// Merged super-cell geometry ready to upload into one `WorldArena.Slice`.
    struct Built: Sendable {
        let key: Key
        /// Sorted keys of cells actually merged into this super-cell.
        let mergedKeys: [TileKey]
        /// Keys that could not fit `Int16` bounds or `BuildingInfo` 15-bit index limit (caller draws individually).
        let skippedKeys: Set<TileKey>
        let frame: LocalFrame
        let level: Double
        let low: Float
        let high: Float
        let reach: SIMD2<Float>
        let vertices: [BuildingVertex]
        let infos: [BuildingInfo]
        let indices16: [UInt16]
        let indices32: [UInt32]
        let triangles: Int
        var isNarrow: Bool { indices32.isEmpty }
    }

    /// Merges `inputs` at `lod` into a single compact super-cell mesh, dropping buildings already flagged `hidden` or `canopy`.
    /// Returns nil when fewer than 2 cells merge cleanly (caller keeps individual draws).
    static func merge(key: Key, lod: BuildingLevel, inputs: [CellInput]) -> Built? {
        guard inputs.count >= 2 else { return nil }
        // Anchor super-cell at the mean Mercator position and mean elevation of its member cells so `Int16` decimetre coordinates stay small.
        var sumX = 0.0, sumY = 0.0, sumLevel = 0.0
        for c in inputs {
            sumX += c.frame.x
            sumY += c.frame.y
            sumLevel += c.level
        }
        let invN = 1.0 / Double(inputs.count)
        let midX = sumX * invN, midY = sumY * invN
        let midLon = midX * 360.0 - 180.0
        let midLat = atan(sinh(.pi * (1.0 - 2.0 * midY))) * 180.0 / .pi
        let superFrame = LocalFrame(CLLocationCoordinate2D(latitude: midLat, longitude: midLon))
        let superLevel = (sumLevel * invN).rounded()

        var outVerts: [BuildingVertex] = []
        var outInfos: [BuildingInfo] = []
        var outIdx: [UInt32] = []
        var mergedKeys: [TileKey] = []
        var skippedKeys: Set<TileKey> = []
        var minLow = Float.infinity, maxHigh = -Float.infinity
        var maxReachX = 0.0, maxReachY = 0.0

        // Conservative pre-reservation based on input index byte count.
        outVerts.reserveCapacity(inputs.count * 256)
        outInfos.reserveCapacity(inputs.count * 64)
        outIdx.reserveCapacity(inputs.count * 512)
        mergedKeys.reserveCapacity(inputs.count)

        let vStride = MemoryLayout<BuildingVertex>.stride
        let iStride = MemoryLayout<BuildingInfo>.stride

        // Per-cell reusable remap tables to compact only vertices & infos referenced by `lod` solid triangles.
        var vertRemap: [Int32] = []
        var infoRemap: [Int32] = []

        for c in inputs {
            let dx = (c.frame.x - superFrame.x) / superFrame.metre
            let dy = (superFrame.y - c.frame.y) / superFrame.metre
            let scaleXY = c.frame.metre / superFrame.metre
            let dz = c.level - superLevel
            // Quick coarse check whether cell's entire bounding box fits safely inside Int16 decimetres (±3,276.6 m).
            let maxAbsX = abs(dx) + Double(c.reach.x) * scaleXY + 2.0
            let maxAbsY = abs(dy) + Double(c.reach.y) * scaleXY + 2.0
            let maxAbsZ = max(abs(dz + Double(c.low)), abs(dz + Double(c.high))) + 2.0
            guard maxAbsX < 3270.0 && maxAbsY < 3270.0 && maxAbsZ < 3270.0 else {
                skippedKeys.insert(c.cellKey)
                continue
            }

            let nvTotal = c.verticesData.count / vStride
            let noTotal = c.infosData.count / iStride
            let niTotal = c.indicesData.count / 2

            // Rollback checkpoints in case a cell overflows the 15-bit BuildingInfo index cap (32,767).
            let savedV = outVerts.count, savedI = outInfos.count, savedIdx = outIdx.count
            var overflow = false

            c.verticesData.withUnsafeBytes { vRaw in
                c.infosData.withUnsafeBytes { oRaw in
                    c.indicesData.withUnsafeBytes { iRaw in
                        let vPtr = vRaw.bindMemory(to: BuildingVertex.self)
                        let oPtr = oRaw.bindMemory(to: BuildingInfo.self)
                        let iPtr = iRaw.bindMemory(to: UInt16.self)

                        for p in c.parts {
                            let span: BuildingMesh.Span
                            switch lod {
                            case .near: span = p.near
                            case .middle: span = p.middle
                            case .far: span = p.far
                            case .block: span = p.block
                            }
                            let iStart = Int(span.start), iCount = Int(span.count)
                            guard iCount >= 3, iStart + iCount <= niTotal else { continue }
                            let vBase = Int(p.vertices.start), vCount = Int(p.vertices.count)
                            let oBase = Int(p.infos.start), oCount = Int(p.infos.count)
                            guard vBase + vCount <= nvTotal, oBase + oCount <= noTotal else { continue }

                            if vertRemap.count < vCount { vertRemap = Array(repeating: -1, count: vCount) } else { for k in 0..<vCount { vertRemap[k] = -1 } }
                            if infoRemap.count < oCount { infoRemap = Array(repeating: -1, count: oCount) } else { for k in 0..<oCount { infoRemap[k] = -1 } }

                            var t = iStart
                            let iEnd = iStart + (iCount / 3) * 3
                            while t < iEnd {
                                let ia = Int(iPtr[t]), ib = Int(iPtr[t + 1]), ic = Int(iPtr[t + 2])
                                t += 3
                                guard ia < vCount, ib < vCount, ic < vCount else { continue }
                                let va = vPtr[vBase + ia]
                                let bIdxA = Int(va.building & 0x7fff)
                                guard bIdxA < oCount else { continue }
                                // Solid pass skips hidden & canopy buildings (`BuildingShader.buildingVertex`).
                                if oPtr[oBase + bIdxA].flags & (BuildingInfo.hidden | BuildingInfo.canopy) != 0 { continue }

                                // Remap each of the 3 corners.
                                var mapped: (UInt32, UInt32, UInt32) = (0, 0, 0)
                                let locals = (ia, ib, ic)
                                for cornerSlot in 0..<3 {
                                    let li = cornerSlot == 0 ? locals.0 : cornerSlot == 1 ? locals.1 : locals.2
                                    var mv = vertRemap[li]
                                    if mv < 0 {
                                        var v = vPtr[vBase + li]
                                        let lb = Int(v.building & 0x7fff)
                                        guard lb < oCount else { overflow = true; break }
                                        var mo = infoRemap[lb]
                                        if mo < 0 {
                                            guard outInfos.count < 32_767 else { overflow = true; break }
                                            var info = oPtr[oBase + lb]
                                            info.foot += Float(dz)
                                            info.top += Float(dz)
                                            mo = Int32(outInfos.count)
                                            outInfos.append(info)
                                            infoRemap[lb] = mo
                                        }
                                        let mx = dx + Double(v.x) * 0.1 * scaleXY
                                        let my = dy + Double(v.y) * 0.1 * scaleXY
                                        let mz = dz + Double(v.z) * 0.1
                                        let qx = (mx * 10.0).rounded()
                                        let qy = (my * 10.0).rounded()
                                        let qz = (mz * 10.0).rounded()
                                        guard abs(qx) <= 32766 && abs(qy) <= 32766 && abs(qz) <= 32766 else { overflow = true; break }
                                        v.x = Int16(qx)
                                        v.y = Int16(qy)
                                        v.z = Int16(qz)
                                        v.building = (v.building & BuildingVertex.foot) | UInt16(mo)
                                        mv = Int32(outVerts.count)
                                        outVerts.append(v)
                                        vertRemap[li] = mv
                                    }
                                    if cornerSlot == 0 { mapped.0 = UInt32(mv) } else if cornerSlot == 1 { mapped.1 = UInt32(mv) } else { mapped.2 = UInt32(mv) }
                                }
                                if overflow { break }
                                outIdx.append(mapped.0)
                                outIdx.append(mapped.1)
                                outIdx.append(mapped.2)
                            }
                            if overflow { break }
                        }
                    }
                }
            }

            if overflow {
                outVerts.removeSubrange(savedV...)
                outInfos.removeSubrange(savedI...)
                outIdx.removeSubrange(savedIdx...)
                skippedKeys.insert(c.cellKey)
            } else {
                mergedKeys.append(c.cellKey)
                minLow = min(minLow, Float(dz) + c.low)
                maxHigh = max(maxHigh, Float(dz) + c.high)
                maxReachX = max(maxReachX, abs(dx) + Double(c.reach.x) * scaleXY)
                maxReachY = max(maxReachY, abs(dy) + Double(c.reach.y) * scaleXY)
            }
        }

        guard mergedKeys.count >= 2, !outIdx.isEmpty else { return nil }
        mergedKeys.sort(by: Self.less)
        let narrow = outVerts.count <= Int(UInt16.max)
        let idx16: [UInt16] = narrow ? outIdx.map { UInt16($0) } : []
        let idx32: [UInt32] = narrow ? [] : outIdx
        return Built(
            key: key,
            mergedKeys: mergedKeys,
            skippedKeys: skippedKeys,
            frame: superFrame,
            level: superLevel,
            low: minLow,
            high: maxHigh,
            reach: SIMD2(Float(maxReachX), Float(maxReachY)),
            vertices: outVerts,
            infos: outInfos,
            indices16: idx16,
            indices32: idx32,
            triangles: outIdx.count / 3
        )
    }
}
