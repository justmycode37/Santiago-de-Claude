import Metal
import simd

/// The vehicles, with the world's depth (docs/map-3d.md, "Vehicles"): houses, roofs, bridges and land hide them pixel by pixel, and what is
/// hidden is seen through that, pale and without most of its colour. The map says where they are (`MapWorld.drive`), this draws them: a frame costs two draws, or four.
final class TrafficPart: WorldPart {
    /// What the map has handed over last.
    private var traffic: Traffic?
    private var program: (any MTLRenderPipelineState)?
    /// Of all parts the first `far` are drawn with fewer corners.
    private var draw: (ring: any MTLBuffer, coaches: Int, count: Int, far: Int)?
    /// The map has handed over something that no frame has shown yet.
    private(set) var isNew = false
    private var said = -1.0
    /// How far the world is in the picture has changed: the map's own vehicles give way by as much.
    var gives: () -> Void = {}
    /// How far the world is there, 0…1.
    var blend: () -> Double = { 0 }

    /// The map goes on drawing them itself, to see what that costs (`WorldScenes`).
    static var isOff = false

    /// How much of the vehicles this draws, 0…1.
    var share: Double { canDraw ? blend() : 0 }
    var canDraw: Bool { program != nil && !Self.isOff }

    func drive(_ t: Traffic) {
        if t.hasChanged || traffic !== t && !t.coaches.isEmpty { isNew = true }
        traffic = t
    }

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(TrafficShader.source)
        program = try await gpu.pipeline(l, "coachVertex", "coachFragment")
    }

    /// Up to where a cab is quite round, in parts of `WorldFrame.focal`: from there on it is off by half a point, or a little more.
    private static let fine = 0.5

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        (draw, isNew, world.vehicles) = (nil, false, 0)
        guard !Self.isOff, let t = traffic, !t.coaches.isEmpty, let room = world.gpu.ring.room(t.coaches.count, of: Traffic.Coach.self) else { return false }
        let eye = frame.anchor.place(SIMD2(frame.eye.x, frame.eye.y))
        let n = t.coaches.count
        var far = t.order(from: t.zero.metres(eye), beyond: Self.fine * frame.focal) { room.values[$0] = t.coaches[$1] }
        func triangles() -> Int { 2 * (far * TrafficShader.triangles(TrafficShader.rough) + (n - far) * TrafficShader.triangles(TrafficShader.round)) }
        if triangles() > Budget.triangles.vehicles { far = n }
        draw = (world.gpu.ring.buffer, room.offset, n, far)
        world.vehicles = triangles()
        world.triangles += world.vehicles
        world.calls += far == 0 || far == n ? 2 : 4
        return false
    }

    /// (after the fade of this frame is known)
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        let now = share
        if now != said { said = now; gives() }
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        // (after all that is solid, what is still coming too: whatever is before a vehicle has its depth by then)
        guard pass == .moving, let program, let d = draw, let t = traffic else { return }
        var place = frame.place(t.zero)
        e.setRenderPipelineState(program)
        e.setCullMode(.back)
        e.setFrontFacing(.counterClockwise)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(d.ring, offset: d.coaches, index: 3)
        func parts(_ from: Int, _ to: Int, _ round: Int) {
            guard from < to else { return }
            var corners = UInt32(round)
            e.setVertexBytes(&corners, length: 4, index: 4)
            e.setVertexBufferOffset(d.coaches + from * MemoryLayout<Traffic.Coach>.stride, index: 3)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3 * TrafficShader.triangles(round), instanceCount: to - from)
        }
        // First what is hidden, or one train would shine through another.
        for isHidden in [true, false] {
            var hidden: Float = isHidden ? world.look.strong ? TrafficShader.strong : TrafficShader.hidden : 0
            e.setDepthStencilState(isHidden ? world.gpu.behind : world.gpu.nearest)
            e.setFragmentBytes(&hidden, length: 4, index: 2)
            parts(0, d.far, TrafficShader.rough)
            parts(d.far, d.count, TrafficShader.round)
        }
        e.setCullMode(.none)
    }
}
