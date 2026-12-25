// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// Pure unit tests for 4×4 neighbouring building super-cell merging (`BuildingBatch`).
struct BuildingBatchTests {
    private func makeCell(
        key: TileKey,
        coord: CLLocationCoordinate2D,
        level: Double,
        verts: [BuildingVertex],
        infos: [BuildingInfo],
        indices: [UInt16]
    ) -> BuildingBatch.CellInput {
        let part = BuildingMesh.Part(
            vertices: BuildingMesh.Span(0..<verts.count),
            infos: BuildingMesh.Span(0..<infos.count),
            near: BuildingMesh.Span(0..<indices.count),
            middle: BuildingMesh.Span(0..<indices.count),
            far: BuildingMesh.Span(0..<indices.count),
            block: BuildingMesh.Span(0..<indices.count)
        )
        let vData = verts.withUnsafeBytes { Data($0) }
        let oData = infos.withUnsafeBytes { Data($0) }
        let iData = indices.withUnsafeBytes { Data($0) }
        return BuildingBatch.CellInput(
            cellKey: key, frame: LocalFrame(coord), level: level,
            low: 0, high: 30, reach: SIMD2(60, 60),
            parts: [part], verticesData: vData, infosData: oData, indicesData: iData
        )
    }

    @Test func mergesNeighbouringCellsPreservingWorldPositionsAndFlags() throws {
        let k0 = TileKey(0, 100, 200), k1 = TileKey(0, 101, 200)
        #expect(BuildingBatch.key(for: k0, lod: .block) == BuildingBatch.key(for: k1, lod: .block))
        #expect(BuildingBatch.isBatchable(.block) && BuildingBatch.isBatchable(.far) && BuildingBatch.isBatchable(.middle) && !BuildingBatch.isBatchable(.near))

        let c0 = CLLocationCoordinate2D(latitude: 47.3770, longitude: 8.5400)
        let c1 = CLLocationCoordinate2D(latitude: 47.3770, longitude: 8.5416) // ~120 m east
        let v0 = [
            BuildingVertex(x: 0, y: 0, z: 100, building: 0 | BuildingVertex.foot, nx: 0, ny: 0, nz: 127, way: 255),
            BuildingVertex(x: 100, y: 0, z: 100, building: 0, nx: 0, ny: 0, nz: 127, way: 255),
            BuildingVertex(x: 0, y: 100, z: 150, building: 0, nx: 0, ny: 0, nz: 127, way: 255),
            // Second building flagged hidden: must be skipped by solid batch merge.
            BuildingVertex(x: 20, y: 20, z: 50, building: 1, nx: 0, ny: 0, nz: 127, way: 255),
            BuildingVertex(x: 40, y: 20, z: 50, building: 1, nx: 0, ny: 0, nz: 127, way: 255),
            BuildingVertex(x: 20, y: 40, z: 50, building: 1, nx: 0, ny: 0, nz: 127, way: 255),
        ]
        let o0 = [
            BuildingInfo(foot: 0, top: 15, key: 111, flags: BuildingInfo.station),
            BuildingInfo(foot: 0, top: 5, key: 222, flags: BuildingInfo.hidden),
        ]
        let v1 = [
            BuildingVertex(x: -50, y: 0, z: 200, building: 0 | BuildingVertex.foot, nx: 127, ny: 0, nz: 0, way: 254),
            BuildingVertex(x: 50, y: 0, z: 200, building: 0, nx: 127, ny: 0, nz: 0, way: 254),
            BuildingVertex(x: 0, y: 80, z: 250, building: 0, nx: 127, ny: 0, nz: 0, way: 254),
            // Canopy building: must be skipped in solid batch so canopy pass draws it alone.
            BuildingVertex(x: 0, y: 0, z: 80, building: 1, nx: 0, ny: 0, nz: 127, way: 255),
            BuildingVertex(x: 30, y: 0, z: 80, building: 1, nx: 0, ny: 0, nz: 127, way: 255),
            BuildingVertex(x: 0, y: 30, z: 80, building: 1, nx: 0, ny: 0, nz: 127, way: 255),
        ]
        let o1 = [
            BuildingInfo(foot: 2, top: 25, key: 333, flags: 0),
            BuildingInfo(foot: 0, top: 8, key: 444, flags: BuildingInfo.canopy),
        ]
        let in0 = makeCell(key: k0, coord: c0, level: 408.0, verts: v0, infos: o0, indices: [0, 1, 2, 3, 4, 5])
        let in1 = makeCell(key: k1, coord: c1, level: 420.0, verts: v1, infos: o1, indices: [0, 1, 2, 3, 4, 5])
        let bk = BuildingBatch.key(for: k0, lod: .far)

        let built = try #require(BuildingBatch.merge(key: bk, lod: .far, inputs: [in0, in1]))
        #expect(built.mergedKeys == [k0, k1])
        #expect(built.skippedKeys.isEmpty)
        #expect(built.triangles == 2, "hidden and canopy triangles dropped from solid batch")
        #expect(built.infos.count == 2)
        #expect(built.isNarrow)

        // Check foot bit preserved and world coordinates agree within <= 0.1 m (1 decimetre Int16 step).
        let f0 = LocalFrame(c0), f1 = LocalFrame(c1), fs = built.frame
        let vA = built.vertices[Int(built.indices16[0])]
        #expect(vA.building & BuildingVertex.foot != 0)
        #expect(built.infos[Int(vA.building & 0x7fff)].flags == BuildingInfo.station)
        let worldA0 = SIMD3((f0.x - fs.x) / fs.metre, (fs.y - f0.y) / fs.metre, 408.0 + 10.0)
        let worldAB = SIMD3(Double(vA.x) * 0.1, Double(vA.y) * 0.1, built.level + Double(vA.z) * 0.1)
        #expect(simd_distance(worldA0, worldAB) < 0.15)

        let vB = built.vertices[Int(built.indices16[3])]
        #expect(vB.building & BuildingVertex.foot != 0)
        let infoB = built.infos[Int(vB.building & 0x7fff)]
        #expect(infoB.key == 333)
        #expect(abs((built.level + Double(infoB.foot)) - (420.0 + 2.0)) < 0.01)
        let worldB1 = SIMD3((f1.x - fs.x) / fs.metre - 5.0 * (f1.metre / fs.metre), (fs.y - f1.y) / fs.metre, 420.0 + 20.0)
        let worldBB = SIMD3(Double(vB.x) * 0.1, Double(vB.y) * 0.1, built.level + Double(vB.z) * 0.1)
        #expect(simd_distance(worldB1, worldBB) < 0.15)
    }

    @Test func skipsOutOfRangeCellWithoutFailingOthers() throws {
        let k0 = TileKey(0, 0, 0), k1 = TileKey(0, 1, 0), kFar = TileKey(0, 2, 0)
        let c0 = CLLocationCoordinate2D(latitude: 47.3770, longitude: 8.5400)
        let c1 = CLLocationCoordinate2D(latitude: 47.3770, longitude: 8.5416)
        let cFar = CLLocationCoordinate2D(latitude: 47.5000, longitude: 8.5400) // ~13.7 km north: exceeds ±3.27 km Int16 range
        let verts = [
            BuildingVertex(x: 0, y: 0, z: 100, building: 0, nx: 0, ny: 0, nz: 127, way: 255),
            BuildingVertex(x: 50, y: 0, z: 100, building: 0, nx: 0, ny: 0, nz: 127, way: 255),
            BuildingVertex(x: 0, y: 50, z: 100, building: 0, nx: 0, ny: 0, nz: 127, way: 255),
        ]
        let infos = [BuildingInfo(foot: 0, top: 10, key: 1, flags: 0)]
        let inputs = [
            makeCell(key: k0, coord: c0, level: 400, verts: verts, infos: infos, indices: [0, 1, 2]),
            makeCell(key: k1, coord: c1, level: 400, verts: verts, infos: infos, indices: [0, 1, 2]),
            makeCell(key: kFar, coord: cFar, level: 400, verts: verts, infos: infos, indices: [0, 1, 2]),
        ]
        // Note: if mean is dragged away from c0/c1 by cFar, all 3 might exceed range; test 2 close + 1 extreme-reach cell instead.
        var bad = inputs[2]
        bad = BuildingBatch.CellInput(
            cellKey: kFar, frame: LocalFrame(c1), level: 400, low: 0, high: 4000, reach: SIMD2(4000, 4000),
            parts: bad.parts, verticesData: bad.verticesData, infosData: bad.infosData, indicesData: bad.indicesData
        )
        let built = try #require(BuildingBatch.merge(key: BuildingBatch.key(for: k0, lod: .block), lod: .block, inputs: [inputs[0], inputs[1], bad]))
        #expect(built.mergedKeys == [k0, k1])
        #expect(built.skippedKeys == [kFar])
    }
}
