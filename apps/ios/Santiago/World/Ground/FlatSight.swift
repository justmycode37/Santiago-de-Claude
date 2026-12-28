import Metal
import simd

/// What the flat map shows of the ground, kept as a picture: it lies on the land wherever the ground's own pictures are not there yet, so the world need not
/// wait for them, and looks at first as the map just did.
///
/// It is taken in the map's own pass, above the ground and under the lines and names (`SightLayer`): the chip can read there what it has drawn so far. As long as
/// the flat map is drawn under the world it is taken anew in every frame, and goes along with the camera. Whether all tiles were there in a frame is known only
/// when it is done: so it is taken into a second picture, and that becomes the one in use when it is whole.
final class FlatSight {
    private struct Taken { var picture: any MTLTexture, view: FlatView, ground: Int }

    private let gpu: WorldGPU
    private var program: (any MTLRenderPipelineState)?
    /// Bound where there is none: a shader has to have one.
    private let nothing: (any MTLTexture)?
    /// The one in use, and the one of the frame that is being drawn.
    private var used: Taken?, coming: (Taken, frame: Int)?, spare: (any MTLTexture)?
    private var isNew = false, share = 1.0
    /// All of the flat map's tiles were there when it was taken.
    private(set) var isWhole = false

    init(_ gpu: WorldGPU) {
        self.gpu = gpu
        nothing = gpu.device.makeTexture(descriptor: .texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: 1,
            height: 1,
            mipmapped: false
        ))
    }

    /// (a chip that cannot do it has none, and the world waits for its own pictures: the simulator is one)
    func build() async {
        program = try? await gpu.pipeline(
            try await gpu.library(Self.source),
            "sightVertex",
            "sightFragment",
            into: .map,
            isSilent: true
        )
    }
    var isPossible: Bool { program != nil || isStoodIn }

    /// There is one, of this camera.
    var view: FlatView? { used?.view }
    var texture: (any MTLTexture)? { used?.picture ?? nothing }
    /// How much it counts where there is a page, but too coarse a one, 0…1: all while the camera is where it was taken, for then it is as sharp as the screen; less with
    /// each step away from there. One that is not whole only fills what has no page at all.
    var counts: Float { isWhole ? Float(share) : 0 }

    /// Before anything of a frame asks for it. - Parameter ground: which of the map's grounds is wanted (`WorldLook.ground`)
    func frame(_ now: MapCamera, ground: Int) {
        guard let used else { return }
        let away = used.view.away(now)
        if isOver || away >= 1 || used.ground != ground { leave() } else { share = max(0, 1 - 4 * away) }
    }
    private var isOver = false
    /// From the next frame on there is none: this one has been told of it already.
    func end() {
        isOver = used != nil
    }
    /// The ground has pictures of its own everywhere, the map looks different now, or nobody looks at 3D any more.
    func leave() {
        (used, coming, spare, isWhole, isNew, isOver) = (nil, nil, nil, false, false, false)
    }

    /// No more are taken for now, or memory is short: the second one goes, a screen's worth. The one in use stays.
    func rests() {
        (coming, spare) = (nil, nil)
    }
    /// How many it keeps, for the tests.
    var kept: Int { (used == nil ? 0 : 1) + (spare == nil ? 0 : 1) }

    /// In the map's pass: all that is drawn by now.
    func take(_ e: any MTLRenderCommandEncoder, _ camera: MapCamera, pixels: SIMD2<Int>, ground: Int) {
        guard let program, let to = room(pixels) else { return }
        e.setRenderPipelineState(program)
        e.setDepthStencilState(gpu.always)
        e.setCullMode(.none)
        e.setFragmentTexture(to, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        coming = (Taken(picture: to, view: FlatView(camera), ground: ground), gpu.ring.frame)
    }

    /// (never the one in use)
    private func room(_ pixels: SIMD2<Int>) -> (any MTLTexture)? {
        if let p = spare, p.width == pixels.x, p.height == pixels.y { return p }
        let d = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: pixels.x,
            height: pixels.y,
            mipmapped: true
        )
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        spare = gpu.device.makeTexture(descriptor: d)
        spare?.label = "Flat map"
        return spare
    }

    /// The frame it was taken in is done: whether the flat map was whole in it.
    func drawn(whole: Bool) {
        guard let (taken, frame) = coming, frame == gpu.ring.frame else { return }
        coming = nil
        if comes(taken, whole: whole) { isNew = true }
    }

    /// (one that is not whole: only when the last whole one counts for nothing any more)
    private func comes(_ taken: Taken, whole: Bool) -> Bool {
        guard whole || counts == 0 else { return false }
        (spare, used, isWhole, share) = (used?.picture, taken, whole, 1)
        return true
    }

    #if DEBUG && targetEnvironment(simulator)
        /// Another map takes it, where the chip cannot (`SightStandIn`).
        var isStoodIn = false
        func stand(in p: any MTLTexture, _ camera: MapCamera, isWhole: Bool, ground: Int) {
            _ = comes(
                Taken(picture: p, view: FlatView(camera), ground: ground),
                whole: isWhole
            )
        }
    #else
        private let isStoodIn = false
    #endif

    /// Its smaller pictures, for what is seen from the side.
    func before(_ commands: any MTLCommandBuffer) {
        guard isNew, let used, let e = commands.makeBlitCommandEncoder() else { return }
        isNew = false
        e.generateMipmaps(for: used.picture)
        e.endEncoding()
    }

    static let source = """
    vertex float4 sightVertex(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }
    fragment void sightFragment(float4 at [[position]], float4 now [[color(0)]], texture2d<float, access::write> to [[texture(0)]]) { to.write(float4(now.rgb, 1), uint2(at.xy)); }
    """
}
