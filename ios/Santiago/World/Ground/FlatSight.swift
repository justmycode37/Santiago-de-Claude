import Metal
import simd

/// What the flat map shows of the ground, kept as a picture: it lies on the land wherever the ground's own pictures are not there yet, so the world need not
/// wait for them, and looks at first as the map just did.
///
/// It is taken in the map's own pass, above the ground and under the lines and names (`SightLayer`): the chip can read there what it has drawn so far. As long as
/// the flat map is drawn under the world it is taken anew in every frame, and goes along with the camera.
final class FlatSight {
    private let gpu: WorldGPU
    private var program: (any MTLRenderPipelineState)?, picture: (any MTLTexture)?
    /// Bound where there is none: a shader has to have one.
    private let nothing: (any MTLTexture)?
    private var taken: (view: FlatView, frame: Int)?, isNew = false
    /// All of the flat map's tiles were there when it was taken.
    private(set) var isWhole = false
    /// It has been whole since it was last begun: it is better than pages that are too coarse. Until then it only fills what has none.
    private(set) var isGood = false

    init(_ gpu: WorldGPU) {
        self.gpu = gpu
        nothing = gpu.device.makeTexture(descriptor: .texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false))
    }

    /// (a chip that cannot do it has none, and the world waits for its own pictures: the simulator is one)
    func build() async { program = try? await gpu.pipeline(try await gpu.library(Self.source), "sightVertex", "sightFragment", into: .map, isSilent: true) }
    var isPossible: Bool { program != nil || isStoodIn }

    /// There is one, of this camera.
    var view: FlatView? { taken?.view }
    var texture: (any MTLTexture)? { taken == nil ? nothing : picture }

    /// In the map's pass: all that is drawn by now.
    func take(_ e: any MTLRenderCommandEncoder, _ camera: MapCamera, pixels: SIMD2<Int>) {
        guard let program, let to = room(pixels) else { return }
        e.setRenderPipelineState(program)
        e.setDepthStencilState(gpu.always)
        e.setFragmentTexture(to, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        came(camera)
    }
    private func came(_ camera: MapCamera) { (taken, isNew) = ((FlatView(camera), gpu.ring.frame), true) }

    private func room(_ pixels: SIMD2<Int>) -> (any MTLTexture)? {
        if let p = picture, p.width == pixels.x, p.height == pixels.y { return p }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixels.x, height: pixels.y, mipmapped: true)
        d.usage = [.shaderRead, .shaderWrite, .renderTarget]
        d.storageMode = .private
        picture = gpu.device.makeTexture(descriptor: d)
        picture?.label = "Flat map"
        return picture
    }

    /// The frame it was taken in is done: whether the flat map was whole in it.
    func drawn(whole: Bool) { if taken?.frame == gpu.ring.frame { (isWhole, isGood) = (whole, isGood || whole) } }

    #if DEBUG && targetEnvironment(simulator)
    /// Another map takes it, where the chip cannot (`SightStandIn`).
    var isStoodIn = false
    func stand(in p: any MTLTexture, _ camera: MapCamera, isWhole: Bool) { (picture, taken, isNew, self.isWhole, isGood) = (p, (FlatView(camera), -1), false, isWhole, isGood || isWhole) }
    #else
    private let isStoodIn = false
    #endif

    /// Its smaller pictures, for what is seen from the side.
    func before(_ commands: any MTLCommandBuffer) {
        guard isNew, let picture, let e = commands.makeBlitCommandEncoder() else { return }
        isNew = false
        e.generateMipmaps(for: picture)
        e.endEncoding()
    }

    /// The ground has pictures of its own everywhere, or the map looks different now.
    func leave() { (taken, picture, isWhole, isGood, isNew) = (nil, nil, false, false, false) }

    static let source = """
    vertex float4 sightVertex(uint i [[vertex_id]]) { return float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); }
    fragment void sightFragment(float4 at [[position]], float4 now [[color(0)]], texture2d<float, access::write> to [[texture(0)]]) { to.write(float4(now.rgb, 1), uint2(at.xy)); }
    """
}
