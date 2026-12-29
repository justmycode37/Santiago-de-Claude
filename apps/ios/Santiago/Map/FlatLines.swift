import MapLibre
import Metal
import MetalKit
import simd

/// The journey's lines on the flat map, drawn by the world's own program for them (`LineShader`): pale behind the traveller and softly in full colour from their dot on, pale and soft where a ride is under the
/// ground. (MapLibre can do that only by making the line anew for each step of the way.) One layer of the map, where the first of these shapes would lie.
final class FlatLines {
    static let identifier = "journey-lines"
    /// A line and how it looks: as `LinePart.Line`.
    var lines: [LinePart.Line] = [] {
        didSet {
            if lines.map(\.way) != oldValue.map(\.way) { version += 1 }
            layer?.setNeedsDisplay()
        }
    }
    /// The world covers them.
    var isHidden = false { didSet { if isHidden != oldValue { layer?.setNeedsDisplay(); arrive() } } }
    /// They can be drawn from now on: until then MapLibre's own lines stand.
    private(set) var isThere = false
    var came: () -> Void = {}
    /// How many times they have been drawn.
    private(set) var frames = 0
    /// There is no program for them: MapLibre draws them (`MapShape.behind`).
    private(set) var isBroken = false
    var broke: () -> Void = {}
    private(set) weak var layer: Layer?

    private struct Drawn { var buffer: any MTLBuffer, count: Int, middle: LocalFrame, version: Int, lengths: [Double] }
    private var drawn: Drawn?, version = 0, isChoosing = false
    /// The looks of this frame: kept, so that a frame makes none anew.
    private var looks: [LineLook] = []
    /// What the corners were chosen for.
    private var made: (version: Int, middle: LocalFrame, away: Double)?
    private var program: (any MTLRenderPipelineState)?, always: (any MTLDepthStencilState)?, device: (any MTLDevice)?

    /// The share of the distance from the eye two corners may be apart: closer than in the world, where nothing is seen as sharply.
    nonisolated static let share = 0.006
    /// How strong a line in a tunnel is; the first is for what is hidden, and here nothing is.
    static let shares = SIMD2<Float>(1, 0.36)

    init(device: (any MTLDevice)? = MTLCreateSystemDefaultDevice()) {
        self.device = device
        let d = MTLDepthStencilDescriptor()
        (d.depthCompareFunction, d.isDepthWriteEnabled) = (.always, false)
        always = device?.makeDepthStencilState(descriptor: d)
        guard let device, always != nil else { isBroken = true; return }
        Task { [weak self] in
            do {
                let l = try await WorldShaderPack.load(
                    device: device,
                    common: WorldShaders.common,
                    source: LineShader.source
                ).library
                let p = try await WorldGPU.program(device, l, "lineVertex", "lineFragment", blend: .over, into: .map)
                self?.program = p
                self?.arrive()
                self?.layer?.setNeedsDisplay()
            } catch {
                self?.isBroken = true
                self?.broke()
            }
        }
    }

    /// (while they are seen only with their first corners: no frame without a line)
    private func arrive() {
        guard !isThere, program != nil, isHidden || drawn != nil else { return }
        isThere = true
        came()
    }

    func make() -> MLNStyleLayer {
        let l = Layer(identifier: Self.identifier)
        l.lines = self
        layer = l
        return l
    }

    final class Layer: MLNCustomStyleLayer {
        weak var lines: FlatLines?
        nonisolated override func draw(in mapView: MLNMapView, with context: MLNStyleLayerDrawingContext) {
            MainActor.assumeIsolated {
                guard let e = self.renderEncoder,
                      let size = mapView.backendResource().mtkView?.drawableSize else { return }
                lines?.draw(e, MapCamera(context), pixels: SIMD2(Float(size.width), Float(size.height)))
            }
        }
    }

    func draw(_ e: any MTLRenderCommandEncoder, _ camera: MapCamera, pixels: SIMD2<Float>) {
        guard !isHidden else { return }
        guard !lines.isEmpty else { (drawn, made) = (nil, nil); return }
        choose(camera)
        guard let program, let always, let device, let d = drawn, d.lengths.count == lines.count, d.count > 1,
              camera.size.width > 0 else { return }
        let anchor = LocalFrame(camera.middle), frame = WorldFrame(camera, anchor: anchor, shift: 0, rise: 1),
            scale = pixels.x / Float(camera.size.width)
        let metre = 1 / MapCamera.pointsPerMetre(camera.middle.latitude, camera.zoom)
        var world = WorldUniforms(), place = frame.place(d.middle), count = UInt32(d.count), shares = Self.shares,
            long: (any MTLBuffer)?
        (world.clip, world.pixels, world.eyeHeight, world.rise) = (frame.clip, pixels, Float(frame.eye.z), 1)
        place.a = Float(simd_length(frame.eye - frame.metres(camera.middle, height: 0)))
        looks.removeAll(keepingCapacity: true)
        for (i, l) in lines.enumerated() { looks.append(LineLook(
            l.look(camera.zoom),
            scale: scale,
            metre: metre,
            length: d.lengths[i]
        )) }
        // (Metal takes 4 KB along with the draw itself, 64 lines; no journey has more, but a buffer would do for one)
        let bytes = looks.count * MemoryLayout<LineLook>.stride
        if bytes > 4096 { long = device.makeBuffer(
            bytes: looks,
            length: bytes,
            options: .storageModeShared
        ); guard long != nil else { return } }
        frames += 1
        e.setRenderPipelineState(program)
        e.setDepthStencilState(always)
        e.setCullMode(.none)
        e.setVertexBytes(&world, length: MemoryLayout<WorldUniforms>.stride, index: 0)
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBuffer(d.buffer, offset: 0, index: 3)
        if let long { e.setVertexBuffer(long, offset: 0, index: 4) } else { e.setVertexBytes(
            looks,
            length: bytes,
            index: 4
        ) }
        e.setVertexBytes(&count, length: 4, index: 5)
        if let long { e.setFragmentBuffer(long, offset: 0, index: 2) } else { e.setFragmentBytes(
            looks,
            length: bytes,
            index: 2
        ) }
        e.setFragmentBytes(&shares, length: MemoryLayout<SIMD2<Float>>.stride, index: 3)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: d.count - 1)
    }

    /// The corners for where the camera is: away from the main thread; until they are there those of before are drawn.
    private func choose(_ camera: MapCamera) {
        let away = MapCamera.away(camera), middle = LocalFrame(camera.middle)
        guard !isChoosing else { return }
        if let m = made, m.version == version, abs(log2(away / m.away)) < 0.2,
           simd_length(m.middle.metres(camera.middle)) < away * 0.15 { return }
        made = (version, middle, away)
        isChoosing = true
        Task { [weak self, ways = lines.map(\.way), version, device] in
            let l = await Self.corners(ways, camera.middle, away)
            guard let self else { return }
            isChoosing = false
            if l.corners.isEmpty { drawn = nil } else {
                let all = l.corners.map { k in
                    LineShader.Corner(
                        x: Float((k.at.x - middle.x) / middle.metre),
                        y: Float((middle.y - k.at.y) / middle.metre),
                        z: 0,
                        along: Float(k.along),
                        before: 0,
                        deep: k.deep,
                        look: UInt32(k.line) | (k.starts ? LineShader.Corner.starts : 0)
                    )
                }
                guard let buffer = all.withUnsafeBytes({ device?.makeBuffer(
                    bytes: $0.baseAddress!,
                    length: $0.count,
                    options: .storageModeShared
                ) }) else { return }
                drawn = Drawn(buffer: buffer, count: all.count, middle: middle, version: version, lengths: l.lengths)
            }
            arrive()
            layer?.setNeedsDisplay()
        }
    }
    @concurrent private nonisolated static func corners(_ l: [WorldLine], _ eye: CLLocationCoordinate2D,
                                                        _ up: Double) async -> WorldLines
    {
        WorldLines(
            l,
            eye: eye,
            up: up,
            share: share
        )
    }
}

extension LinePart.Line {
    /// One of the map's `.line`s as it lies on the flat map.
    init?(flat s: MapShape, _ t: MapTheme) {
        guard case .line(let way) = s.geometry, let c = s.stroke?.resolvedColor(with: t.traits) else { return nil }
        var (r, g, b, a) = (CGFloat(), CGFloat(), CGFloat(), CGFloat())
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        let ink = SIMD4(Float(r), Float(g), Float(b), Float(a * s.alpha))
        let paper = LinePart.paper(dark: t.dark, satellite: t.satellite)
        self.init(way: WorldLine(ways: [way], trim: s.trim, tunnels: s.tunnels)) { zoom in
            LinePart.Look(
                colour: s.zooms.contains(zoom) ? ink : .zero,
                width: s.width.value(at: zoom),
                dash: s.dash,
                isRound: s.cap == .round,
                passed: s.passed?.now(CACurrentMediaTime()),
                pale: s.passed?.pale ?? 1,
                paper: paper,
                isEdge: s.isEdge,
                piece: s.piece
            )
        }
    }
}
