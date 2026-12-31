import CoreLocation
import Foundation
import simd

/// The cut through the ground round the place one looks into, and on it a rounded edge that lies on the land: the shared rules make it for the land there is. Made anew when finer land has come.
nonisolated struct LevelRim: Sendable {
    let vertices: [LevelVertex], indices: [UInt32]
    /// The land along it, to see whether another one makes a difference: places, and metres above the sea; and how much of one that takes.
    private let land: [(at: SIMD2<Double>, height: Float)], off: Float

    private struct Head: Decodable { let vertices: Int, indices: Int, watched: [Int], off: Float }

    /// - Parameters:
    ///   - frame: what the field's metres are measured from
    ///   - sea: metres above the sea of the station's level 0
    init(_ f: LevelMesh.Floor, frame: LocalFrame, sea: Double, land height: (CLLocationCoordinate2D) -> Double?) {
        let asked = f.rings.asked,
            places = (0 ..< asked.count / 2).map { SIMD2(Double(asked[2 * $0]), Double(asked[2 * $0 + 1])) },
            heights = places.map { Float((height(frame.place($0)) ?? sea) - sea) }
        var batch = SceneBatch(132)
        batch.add(Float(f.id))
        batch.add(Float(f.top))
        batch.add(UInt32(f.rings.sizes.count))
        batch.append(f.rings.sizes)
        batch.append(f.rings.points)
        batch.append(heights)
        guard batch.prepare(), let head = batch.header(Head.self) else {
            (vertices, indices, land, off) = ([], [], [], .infinity)
            return
        }
        vertices = batch.array(head.vertices / MemoryLayout<LevelVertex>.stride)
        indices = batch.array(head.indices)
        land = head.watched.map { (places[$0], heights[$0] + Float(sea)) }
        off = head.off
    }

    /// Whether the land along it is another one now, by more than one sees.
    func isOff(frame: LocalFrame, land height: (CLLocationCoordinate2D) -> Double?) -> Bool {
        land.contains { l in
            height(frame.place(l.at)).map { abs(Float($0) - l.height) > off } ?? false
        }
    }
}
