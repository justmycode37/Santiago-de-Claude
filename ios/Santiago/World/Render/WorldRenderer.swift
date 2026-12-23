import CoreLocation
import Metal
import os
import QuartzCore
import simd

/// Draws the world, frame by frame, into the map's: first into pictures of its own (`prepare`, before the map draws), then
/// that picture into the map's pass (`compose`).
///
/// A frame: tiles handed over → parts choose → copies → the sun's depth → solid, decal, glass → the map's pass.
final class WorldRenderer {
    let gpu: WorldGPU, context: WorldContext
    private(set) var parts: [any WorldPart] = []
    private var waiting: [any WorldPart] = []
    private var anchor = WorldAnchor()
    private(set) var budget = Budget()
    private(set) var frame: WorldFrame?
    private var last = 0.0
    private var compose: (any MTLRenderPipelineState)?
    private var targets: Targets?, sunMap: (any MTLTexture)?
    /// The share of the targets this frame is drawn into.
    private var part = SIMD2<Float>(1, 1)
    private var drawn = false
    private let signposts = OSSignposter(subsystem: "app.omniroute.santiago", category: "World")
    /// The world wants another frame although the map stands still.
    var wantsFrame: () -> Void = {}
    /// Seconds the last frames took of the main thread, for the measuring scene.
    private(set) var numbers = WorldNumbers()

    private struct Targets { var colour: any MTLTexture, depth: any MTLTexture, picture: any MTLTexture }

    init?(device: any MTLDevice, feed: TileFeed) {
        guard let gpu = WorldGPU(device) else { return nil }
        self.gpu = gpu
        context = WorldContext(gpu: gpu, feed: feed)
        feed.arrived = { [weak self] in self?.wantsFrame() }
        Task { await build() }
    }

    /// From this frame of tilt to that one the flat map gives way.
    static func blend(pitch: Double) -> Double { let t = min(1, max(0, (pitch - 2) / 10)); return t * t * (3 - 2 * t) }

    func add(_ part: any WorldPart) {
        waiting.append(part)
        if let g = part as? any WorldGround { context.ground = g }
        if compose != nil { Task { await buildParts() } }
    }

    private func build() async {
        do {
            let library = try await gpu.library(WorldShaders.compose), d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: "composeVertex")
            d.fragmentFunction = library.makeFunction(name: "composeFragment")
            // (as MapLibre's pass is)
            d.colorAttachments[0].pixelFormat = .bgra8Unorm
            d.depthAttachmentPixelFormat = .depth32Float_stencil8
            d.stencilAttachmentPixelFormat = .depth32Float_stencil8
            let c = d.colorAttachments[0]!
            c.isBlendingEnabled = true
            (c.sourceRGBBlendFactor, c.destinationRGBBlendFactor, c.sourceAlphaBlendFactor, c.destinationAlphaBlendFactor) = (.one, .oneMinusSourceAlpha, .one, .oneMinusSourceAlpha)
            compose = try await gpu.device.makeRenderPipelineState(descriptor: d)
            await buildParts()
        } catch { Logger(subsystem: "app.omniroute.santiago", category: "World").error("no world: \(error)") }
    }

    private func buildParts() async {
        while !waiting.isEmpty {
            let part = waiting.removeFirst()
            do {
                try await part.build(gpu)
                parts.append(part)
                wantsFrame()
            } catch { Logger(subsystem: "app.omniroute.santiago", category: "World").error("without \(String(describing: type(of: part))): \(error)") }
        }
    }

    // MARK: A frame

    /// - Parameters:
    ///   - pixels: of the map's picture
    ///   - due: seconds between two frames of the screen
    func prepare(_ camera: MapCamera, _ commands: any MTLCommandBuffer, pixels: SIMD2<Int>, due: Double = 1 / 60) {
        drawn = false
        context.blend = Self.blend(pitch: camera.pitch)
        guard context.blend > 0, compose != nil, !parts.isEmpty, pixels.x > 0, pixels.y > 0 else { last = 0; return }
        let began = CACurrentMediaTime(), mark = signposts.beginInterval("prepare")
        defer { signposts.endInterval("prepare", mark) }
        let step = last == 0 ? 0 : began - last
        last = began
        if step > 0 { budget.frame(interval: step, due: due, gpu: gpu.ring.gpuTime) }
        context.quality = budget.quality

        gpu.ring.begin(commands)
        gpu.arena.sweep(finished: gpu.ring.finished)
        var again = context.feed.deliver()
        let scale = Double(pixels.x) / Double(max(1, camera.size.width))
        let (frame, settled) = anchor.frame(for: camera, scale: scale, time: began, step: step) { self.context.height(at: $0) }
        self.frame = frame
        for p in parts where p.prepare(frame, context) { again = true }
        guard let targets = targets(pixels) else { return }

        for p in parts { p.before(commands, frame, context) }
        let q = Float(context.quality.resolution), used = SIMD2<Float>((SIMD2<Float>(pixels) * q).rounded(.up))
        part = used / SIMD2<Float>(pixels)
        let sun = context.quality.shadow ? sunMatrix(frame) : nil
        let uniforms = gpu.ring.write(uniforms(frame, used, sun))
        if sun != nil, let map = sunTexture() {
            let d = MTLRenderPassDescriptor()
            d.depthAttachment.texture = map
            d.depthAttachment.loadAction = .clear
            d.depthAttachment.clearDepth = 1
            d.depthAttachment.storeAction = .store
            if let e = commands.makeRenderCommandEncoder(descriptor: d) {
                e.label = "Sun"
                e.setVertexBuffer(gpu.ring.buffer, offset: uniforms, index: 0)
                e.setDepthStencilState(gpu.shadow)
                e.setDepthBias(2, slopeScale: 2, clamp: 0.02)
                e.setDepthClipMode(.clamp)
                for p in parts { p.encode(.shadow, e, frame, context) }
                e.endEncoding()
            }
        }
        let d = MTLRenderPassDescriptor(), a = d.colorAttachments[0]!, isWhole = context.ground?.isThere == true, sky = context.look.sky
        a.texture = targets.colour
        a.resolveTexture = targets.picture
        a.loadAction = .clear
        a.clearColor = isWhole ? MTLClearColor(red: Double(sky.x), green: Double(sky.y), blue: Double(sky.z), alpha: 1) : MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        a.storeAction = .multisampleResolve
        d.depthAttachment.texture = targets.depth
        d.depthAttachment.loadAction = .clear
        d.depthAttachment.clearDepth = 0
        d.depthAttachment.storeAction = .dontCare
        guard let e = commands.makeRenderCommandEncoder(descriptor: d) else { return }
        e.label = "World"
        e.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(used.x), height: Double(used.y), znear: 0, zfar: 1))
        e.setScissorRect(MTLScissorRect(x: 0, y: 0, width: Int(used.x), height: Int(used.y)))
        e.setVertexBuffer(gpu.ring.buffer, offset: uniforms, index: 0)
        e.setFragmentBuffer(gpu.ring.buffer, offset: uniforms, index: 0)
        if let map = sunTexture() { e.setFragmentTexture(map, index: 0) }
        context.ground?.bind(e)
        for pass in [WorldPass.solid, .decal, .glass] {
            e.setDepthStencilState(pass == .solid ? gpu.nearest : gpu.tested)
            for p in parts { p.encode(pass, e, frame, context) }
        }
        e.endEncoding()
        drawn = true
        if again || !settled { wantsFrame() }
        numbers.add(cpu: CACurrentMediaTime() - began, gpu: gpu.ring.gpuTime, interval: step)
    }

    /// Into the map's own pass.
    func compose(_ e: any MTLRenderCommandEncoder) {
        guard drawn, let compose, let targets else { return }
        var blend = Float(context.blend), part = part
        e.setRenderPipelineState(compose)
        e.setDepthStencilState(gpu.always)
        e.setVertexBytes(&part, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        e.setFragmentBytes(&blend, length: MemoryLayout<Float>.stride, index: 0)
        e.setFragmentTexture(targets.picture, index: 0)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
    }

    /// The system is short of memory.
    func shrink() {
        parts.forEach { $0.shrink() }
        gpu.arena.shrink()
    }

    func strain(_ s: Budget.Strain) { budget.strain = s }

    // MARK: What it draws into

    private func targets(_ pixels: SIMD2<Int>) -> Targets? {
        if let t = targets, t.picture.width == pixels.x, t.picture.height == pixels.y { return t }
        func texture(_ format: MTLPixelFormat, _ samples: Int, _ usage: MTLTextureUsage) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: pixels.x, height: pixels.y, mipmapped: false)
            d.usage = usage
            d.storageMode = .private
            if samples > 1 {
                (d.textureType, d.sampleCount) = (.type2DMultisample, samples)
                // Never leaves the chip's own tiles: no memory at all. (The simulator cannot do that.)
                #if !targetEnvironment(simulator)
                d.storageMode = .memoryless
                #endif
            }
            return gpu.device.makeTexture(descriptor: d)
        }
        guard let c = texture(WorldGPU.colour, WorldGPU.samples, .renderTarget), let z = texture(WorldGPU.depth, WorldGPU.samples, .renderTarget),
              let p = texture(WorldGPU.colour, 1, [.renderTarget, .shaderRead]) else { return nil }
        targets = Targets(colour: c, depth: z, picture: p)
        return targets
    }

    private func sunTexture() -> (any MTLTexture)? {
        if sunMap == nil {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .depth32Float, width: 2048, height: 2048, mipmapped: false)
            d.usage = [.renderTarget, .shaderRead]
            d.storageMode = .private
            sunMap = gpu.device.makeTexture(descriptor: d)
        }
        return sunMap
    }

    /// The sun's view of what is near: a square round the middle of the map, moved by whole pixels of its own so that the
    /// shade's edges do not crawl.
    private func sunMatrix(_ f: WorldFrame) -> simd_float4x4 {
        let away = simd_length(f.eye - f.middle), half = min(900, max(120, away * 0.75)).rounded(.up), deep = 1200.0
        let sun = simd_normalize(SIMD3<Double>(context.look.sun)), right = simd_normalize(simd_cross(SIMD3(0, 1, 0), sun)), up = simd_cross(sun, right)
        let ahead = SIMD3(f.look.x, f.look.y, 0) * half * 0.5, middle = f.middle + ahead, pixel = 2 * half / 2048
        let x = (simd_dot(middle, right) / pixel).rounded() * pixel, y = (simd_dot(middle, up) / pixel).rounded() * pixel, z = simd_dot(middle, sun), e = f.eye
        return simd_float4x4(rows: [
            SIMD4<Float>(SIMD4(right / half, (simd_dot(e, right) - x) / half)),
            SIMD4<Float>(SIMD4(up / half, (simd_dot(e, up) - y) / half)),
            SIMD4<Float>(SIMD4(-sun / (2 * deep), 0.5 - (simd_dot(e, sun) - z) / (2 * deep))),
            SIMD4(0, 0, 0, 1),
        ])
    }

    private func uniforms(_ f: WorldFrame, _ pixels: SIMD2<Float>, _ sun: simd_float4x4?) -> WorldUniforms {
        let l = context.look
        var u = WorldUniforms()
        u.clip = f.clip
        u.shadow = sun ?? matrix_identity_float4x4
        u.shadowed = sun == nil ? 0 : 1
        u.sun = SIMD4(l.sun, l.sunlight)
        u.sky = SIMD4(l.sky, 1)
        u.haze = SIMD4(l.haze, l.hazeAway)
        (u.wall, u.roof, u.edge) = (SIMD4(l.wall, 1), SIMD4(l.roof, 1), SIMD4(l.edge, 1))
        u.pixels = pixels
        // (seconds within the hour: a phone's small numbers)
        u.time = Float(f.time.truncatingRemainder(dividingBy: 3600))
        u.eyeHeight = Float(f.eye.z)
        u.focal = Float(f.focal * f.scale) * Float(context.quality.resolution)
        (u.dark, u.satellite, u.shade) = (l.isDark ? 1 : 0, l.satellite ? 1 : 0, l.shade)
        return u
    }
}

/// What the last frames took, for the measuring scene.
struct WorldNumbers {
    private(set) var cpu: [Double] = [], gpu: [Double] = [], intervals: [Double] = []
    /// Off: nothing is kept, nothing allocated.
    var on = false { didSet { (cpu, gpu, intervals) = ([], [], []); [\Self.cpu, \.gpu, \.intervals].forEach { self[keyPath: $0].reserveCapacity(20_000) } } }

    mutating func add(cpu c: Double, gpu g: Double, interval: Double) {
        guard on, cpu.count < 20_000 else { return }
        cpu.append(c); gpu.append(g); intervals.append(interval)
    }

    static func share(_ v: [Double], _ p: Double) -> Double { v.isEmpty ? 0 : v.sorted()[min(v.count - 1, Int(Double(v.count) * p))] }
}
