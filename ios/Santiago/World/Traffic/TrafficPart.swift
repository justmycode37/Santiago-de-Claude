import Metal
import simd

/// The vehicles, with the world's depth (docs/map-3d.md, "Vehicles"): houses, roofs, bridges and land hide them pixel by pixel, and what is
/// hidden is seen through that, pale and without most of its colour. The map says where they are (`MapWorld.drive`), this draws them: a frame costs two draws.
final class TrafficPart: WorldPart {
    /// What the map has handed over last.
    private var traffic: Traffic?
    private var program: (any MTLRenderPipelineState)?
    private var draw: (ring: any MTLBuffer, near: Int, coaches: Int, count: Int)?
    private var said = -1.0
    /// How far the world is in the picture has changed: the map's own vehicles give way by as much.
    var gives: () -> Void = {}
    /// How far the world is there, 0…1.
    var blend: () -> Double = { 0 }

    /// The map goes on drawing them itself, to see what that costs (`WorldScenes`).
    static var isOff = false

    /// How much of the vehicles this draws, 0…1.
    var share: Double { program == nil || Self.isOff ? 0 : blend() }

    func drive(_ t: Traffic) { traffic = t }

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(TrafficShader.source)
        program = try await gpu.pipeline(l, "coachVertex", "coachFragment")
    }

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        draw = nil
        guard !Self.isOff, let t = traffic, !t.coaches.isEmpty, let room = world.gpu.ring.room(t.coaches.count, of: Traffic.Coach.self) else { return false }
        let eye = frame.anchor.place(SIMD2(frame.eye.x, frame.eye.y))
        t.order(from: t.zero.metres(eye)) { room.values[$0] = t.coaches[$1] }
        draw = (world.gpu.ring.buffer, 0, room.offset, t.coaches.count)
        world.triangles += 2 * TrafficShader.triangles * t.coaches.count
        world.calls += 2
        return false
    }

    /// (after the fade of this frame is known)
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        let now = share
        if now != said { said = now; gives() }
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        // (after all that is solid, what is still coming too: whatever is before a vehicle has its depth by then)
        guard pass == .fading, let program, let d = draw, let t = traffic else { return }
        var place = frame.place(t.zero)
        e.setRenderPipelineState(program)
        e.setCullMode(.back)
        e.setFrontFacing(.counterClockwise)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(d.ring, offset: d.coaches, index: 3)
        // First what is hidden, or one train would shine through another.
        for isHidden in [true, false] {
            var hidden: Float = isHidden ? world.look.strong ? TrafficShader.strong : TrafficShader.hidden : 0
            e.setDepthStencilState(isHidden ? world.gpu.behind : world.gpu.nearest)
            e.setFragmentBytes(&hidden, length: 4, index: 2)
            e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: TrafficShader.corners, instanceCount: d.count)
        }
        e.setCullMode(.none)
    }
}
