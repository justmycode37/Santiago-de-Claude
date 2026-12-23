import CoreLocation
import Darwin
import Metal
import os
import QuartzCore
import simd

/// Draws the world, frame by frame, into the map's: first into pictures of its own (`prepare`, before the map draws), then
/// that picture into the map's pass (`compose`).
///
/// A frame: tiles handed over → parts choose → copies → solid, fading, decal, glass → the map's pass.
final class WorldRenderer {
    let gpu: WorldGPU, context: WorldContext
    private(set) var parts: [any WorldPart] = []
    private var waiting: [any WorldPart] = []
    private var anchor = WorldAnchor()
    private(set) var budget = Budget()
    private(set) var frame: WorldFrame?
    /// The map's of the last frame.
    private(set) var camera: MapCamera?
    /// How far the eye is lifted out of the way of the land, metres.
    var raised: Double { anchor.raised }
    private var last = 0.0
    private var compose: (any MTLRenderPipelineState)?
    /// Every part has its programs, or was given up.
    var isBuilt: Bool { compose != nil && waiting.isEmpty && building == 0 }
    private var building = 0
    private var targets: Targets?
    private let passDescriptor = MTLRenderPassDescriptor()
    /// State of the last rendered `targets.picture`: when everything is identical and settled at rest, the picture is reused without drawing.
    private struct Rendered {
        var camera: MapCamera, look: WorldLook, quality: Budget.Quality, pixels: SIMD2<Int>
        var isStored: Bool, generation: Int, triangles: Int, calls: Int, moving: Bool
    }
    private var rendered: Rendered?
    /// 0 while the flat map is seen, 1 once the world is all there is.
    private(set) var blend = 0.0
    /// The share of the targets this frame is drawn into.
    private var part = SIMD2<Float>(1, 1)
    private var drawn = false
    /// Heights are drawn differently from the frame before: markers go along.
    var heightsMoved: () -> Void = {}
    /// Finer land has come under a map that stands still: its middle is no longer on it (`rest`).
    var middleMoved: () -> Void = {}
    /// The world begins to be seen, or is gone: names stand in it only then.
    var showing: (Bool) -> Void = { _ in }
    private var restedAt = Double.nan
    private var lastHeights = SIMD2<Double>()
    /// The world covers the whole map (true), or the flat one is needed again (false): never called from within a frame.
    var covering: (Bool) -> Void = { _ in }
    private var covers = false
    /// Degrees of tilt the flat map is needed again below, and hidden above.
    private static let hides = 6.0...8.0
    /// Frames the flat map has to come back in before the world fades.
    private var wait = 0
    /// Off for pictures and with nothing moving: the world is there at once.
    var fades = true
    private let signposts = OSSignposter(subsystem: "app.omniroute.santiago", category: "World")
    /// The world wants another frame although the map stands still.
    var wantsFrame: () -> Void = {}
    /// Seconds the last frame took of the main thread (total, prepare, encode, compose), plus optional thread processor time (`CLOCK_THREAD_CPUTIME_ID`).
    private(set) var cpu = 0.0, cpuPrepare = 0.0, cpuEncode = 0.0, cpuCompose = 0.0
    var measureThreadCPU = false
    private(set) var threadPrepare = 0.0, threadEncode = 0.0, threadCompose = 0.0
    @inline(__always) private static func threadSeconds() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) * 1e-9 }
    /// Optional clock for deterministic flight measurements; nil uses `CACurrentMediaTime()`.
    var clock: (() -> Double)?
    /// Per-part timings in seconds when profiling.
    var profileParts = false
    private(set) var partPrepare: [Double] = [], partEncode: [Double] = []
    /// All of the last frames', for the measuring scene.
    var numbers = WorldNumbers()

    private struct Targets { var colour: any MTLTexture, depth: any MTLTexture, picture: any MTLTexture, away: any MTLTexture, isStored: Bool }

    init?(device: any MTLDevice, feed: TileFeed) {
        guard let gpu = WorldGPU(device) else { return nil }
        self.gpu = gpu
        context = WorldContext(gpu: gpu, feed: feed)
        feed.arrived = { [weak self] in
            self?.context.generation &+= 1
            self?.wantsFrame()
        }
        Task { await build() }
    }

    /// Points the land in the middle may be off for the world to come in.
    private static let clear = 12.0
    /// Off for pictures: they are to show everything however slowly they are taken.
    var keepsUp = true
    /// Seconds the flat map takes to give way, and to come back.
    private static let fade = 0.18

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
            await gpu.buildICB()
            await buildParts()
        } catch { giveUp("no world: \(error)") }
    }

    /// What could not be built, for the tests: on a phone the rest goes on without it.
    private(set) var troubles: [String] = []
    private func giveUp(_ why: String) {
        troubles.append(why)
        Logger(subsystem: "app.omniroute.santiago", category: "World").error("\(why, privacy: .public)")
    }

    private func buildParts() async {
        while !waiting.isEmpty {
            let part = waiting.removeFirst()
            building += 1
            defer { building -= 1 }
            do {
                try await part.build(gpu)
                parts.append(part)
                context.generation &+= 1
                wantsFrame()
            } catch { giveUp("without \(type(of: part)): \(error)") }
        }
    }

    // MARK: A frame

    /// - Parameters:
    ///   - pixels: of the map's picture
    ///   - due: seconds between two frames of the screen
    func prepare(_ camera: MapCamera, _ commands: any MTLCommandBuffer, pixels: SIMD2<Int>, due: Double = 1 / 60) {
        drawn = false
        let isStill = self.camera == camera
        self.camera = camera
        // (without land there is nothing to look at: the flat map stays, tilted, and says nothing)
        let wanted = camera.pitch > WorldFrame.flat && compose != nil && !parts.isEmpty && context.ground != nil
        guard wanted || blend > 0, pixels.x > 0, pixels.y > 0, camera.size.width > 0 else { last = 0; return }
        let wallBegan = CACurrentMediaTime(), began = clock?() ?? wallBegan, mark = signposts.beginInterval("prepare")
        let threadBegan = measureThreadCPU ? Self.threadSeconds() : 0
        defer { signposts.endInterval("prepare", mark) }
        let step = last == 0 ? 0 : began - last
        last = began
        // (a frame that had time says nothing about whether the phone keeps up, nor does the first second, when all is made new)
        if keepsUp, step > 0 {
            if hadTime { if isStill { budget.rest(min(step, 1)) } } else if blend == 1, began - cameAt > 1 { budget.frame(interval: step, due: due, gpu: gpu.ring.gpuTime, loads: context.feed.delivered > 0) }
        }
        if blend == 0 { cameAt = began }
        if gpu.ring.overflowed { gpu.ring.forgetOverflow(); overflowedAt = began; budget.lost() }
        context.quality = budget.quality
        context.begin()

        gpu.arena.sweep(finished: gpu.ring.finished)
        var again = context.feed.deliver()
        if context.feed.delivered > 0 { context.generation &+= 1 }

        // Nothing moved and nothing changed since the last settled picture: reuse `targets.picture` with zero draw work.
        let wantStored = began - overflowedAt < Self.storesFor
        if isStill, !again, !context.feed.isBusy, !gpu.arena.hasLeaving, blend == 1, wanted, wait == 0,
           let last = rendered, !last.moving, last.camera == camera, last.look == context.look, last.quality == context.quality,
           last.pixels == pixels, last.isStored == wantStored, last.generation == context.generation,
           let t = targets, t.picture.width == pixels.x, t.picture.height == pixels.y, t.isStored == wantStored {
            drawn = true
            context.triangles = last.triangles
            context.calls = last.calls
            let wallEnded = CACurrentMediaTime()
            cpuPrepare = wallEnded - wallBegan; cpuEncode = 0; cpu = cpuPrepare
            if measureThreadCPU { threadPrepare = Self.threadSeconds() - threadBegan; threadEncode = 0 }
            if profileParts {
                if partPrepare.count != parts.count { partPrepare = [Double](repeating: 0, count: parts.count) }
                if partEncode.count != parts.count { partEncode = [Double](repeating: 0, count: parts.count) }
                for i in parts.indices { partPrepare[i] = 0; partEncode[i] = 0 }
            }
            if budget.isLow { context.soon(0.3) }
            follow(false)
            return
        }

        gpu.ring.begin(commands)
        let scale = Double(pixels.x) / Double(camera.size.width)
        // How many points the land in the middle may still be off: what is drawn there would move that much.
        let isClear: Bool
        if blend > 0, !anchor.isLoose {
            isClear = true
        } else {
            let points = Double(camera.size.height) / 2 / tan(camera.fieldOfView * .pi / 360) / MapCamera.away(camera)
            isClear = context.ground?.off(at: camera.middle).map { $0 * points < Self.clear } ?? false
        }
        let (frame, settled) = anchor.frame(for: camera, scale: scale, time: began, step: step, isClear: isClear, isShown: blend > 0) { self.context.height(at: $0) }
        self.frame = frame
        if lastHeights != SIMD2(frame.shift, frame.rise) { lastHeights = SIMD2(frame.shift, frame.rise); heightsMoved() }
        if isStill, blend == 1, !anchor.isLoose, let h = context.height(at: camera.middle), abs(h - frame.shift) > 0.5, h != restedAt { restedAt = h; middleMoved() }
        if profileParts {
            if partPrepare.count != parts.count { partPrepare = [Double](repeating: 0, count: parts.count) }
            if partEncode.count != parts.count { partEncode = [Double](repeating: 0, count: parts.count) }
            for i in parts.indices {
                let t0 = CACurrentMediaTime()
                if parts[i].prepare(frame, context) { again = true }
                partPrepare[i] = CACurrentMediaTime() - t0
                partEncode[i] = 0
            }
        } else {
            for p in parts where p.prepare(frame, context) { again = true }
        }
        let isShown = wanted && context.ground?.isThere == true && (blend > 0 || isClear), goal = isShown ? 1.0 : 0.0
        // The flat map is back under the world a few degrees before it is seen: it reads a part of its tiles again (6 of 27, measured).
        let hides = camera.pitch > (covers ? Self.hides.lowerBound : Self.hides.upperBound)
        if goal == 0, covers { wait = 3 }
        if goal == 0 || !hides, covers { cover(false) }
        if wait > 0 { wait -= 1; again = true } else if blend != goal {
            let by = fades ? min(step, 0.05) / Self.fade : 1
            let was = blend > 0
            blend = blend < goal ? min(1, blend + by) : max(0, blend - by)
            if was != (blend > 0) { DispatchQueue.main.async { [showing, now = blend > 0] in showing(now) } }
            again = again || blend != goal
            if blend == 0 { left() }
        }
        if blend == 1, goal == 1, hides, !covers { cover(true) }
        guard blend > 0, let targets = targets(pixels) else {
            cpuPrepare = CACurrentMediaTime() - wallBegan; cpuEncode = 0; cpu = cpuPrepare
            if measureThreadCPU { threadPrepare = Self.threadSeconds() - threadBegan; threadEncode = 0 }
            follow(again || !settled); return
        }

        let encodeBegan = CACurrentMediaTime()
        let threadEncBegan = measureThreadCPU ? Self.threadSeconds() : 0
        cpuPrepare = encodeBegan - wallBegan
        if measureThreadCPU { threadPrepare = threadEncBegan - threadBegan }
        let q = Float(context.quality.resolution), used = SIMD2<Float>((SIMD2<Float>(pixels) * q).rounded(.up))
        part = used / SIMD2<Float>(pixels)
        guard let uniforms = gpu.ring.write(uniforms(frame, used)) else { follow(true); return }
        gpu.icb?.begin(frame: gpu.ring.frame, world: gpu.ring.buffer.gpuAddress + UInt64(uniforms), ground: context.ground?.groundAddress ?? 0)
        for p in parts { p.before(commands, frame, context) }
        gpu.icb?.encode(commands, ring: gpu.ring)
        let d = passDescriptor, a = d.colorAttachments[0]!, sky = context.look.sky
        a.texture = targets.colour
        a.resolveTexture = targets.picture
        a.loadAction = .clear
        a.clearColor = MTLClearColor(red: Double(sky.x), green: Double(sky.y), blue: Double(sky.z), alpha: 1)
        a.storeAction = .multisampleResolve
        d.depthAttachment.texture = targets.depth
        d.depthAttachment.loadAction = .clear
        d.depthAttachment.clearDepth = 0
        d.depthAttachment.resolveTexture = targets.away
        d.depthAttachment.storeAction = .multisampleResolve
        guard let e = commands.makeRenderCommandEncoder(descriptor: d) else { return }
        e.label = "World"
        e.setViewport(MTLViewport(originX: 0, originY: 0, width: Double(used.x), height: Double(used.y), znear: 0, zfar: 1))
        e.setScissorRect(MTLScissorRect(x: 0, y: 0, width: Int(used.x), height: Int(used.y)))
        e.setFrontFacing(.counterClockwise)
        if gpu.icb != nil {
            let arenaBufs = gpu.arena.buffers
            if !arenaBufs.isEmpty { e.useResources(arenaBufs, usage: .read, stages: [.vertex, .fragment]) }
            e.useResource(gpu.ring.buffer, usage: .read, stages: [.vertex, .fragment])
            context.ground?.useResources(e)
        }
        e.setVertexBuffer(gpu.ring.buffer, offset: uniforms, index: 0)
        e.setFragmentBuffer(gpu.ring.buffer, offset: uniforms, index: 0)
        context.ground?.bind(e)
        for pass in WorldPass.allCases {
            e.setDepthStencilState(pass == .solid || pass == .fading ? gpu.nearest : gpu.tested)
            if pass == .solid {
                // Foreground first (landmarks, bridges, stations, buildings, trees) so early-Z / HSR skips expensive land fragment work behind them;
                // lines draw last in `.solid` so their `behind` depth test checks against both buildings and land.
                if profileParts {
                    for i in parts.indices where !(parts[i] is any WorldGround) && !(parts[i] is LinePart) {
                        let t0 = CACurrentMediaTime()
                        parts[i].encode(pass, e, frame, context)
                        partEncode[i] += CACurrentMediaTime() - t0
                    }
                    for i in parts.indices where parts[i] is any WorldGround {
                        let t0 = CACurrentMediaTime()
                        parts[i].encode(pass, e, frame, context)
                        partEncode[i] += CACurrentMediaTime() - t0
                    }
                    for i in parts.indices where parts[i] is LinePart {
                        let t0 = CACurrentMediaTime()
                        parts[i].encode(pass, e, frame, context)
                        partEncode[i] += CACurrentMediaTime() - t0
                    }
                } else {
                    for p in parts where !(p is any WorldGround) && !(p is LinePart) { p.encode(pass, e, frame, context) }
                    for p in parts where p is any WorldGround { p.encode(pass, e, frame, context) }
                    for p in parts where p is LinePart { p.encode(pass, e, frame, context) }
                }
            } else if profileParts {
                for i in parts.indices {
                    let t0 = CACurrentMediaTime()
                    parts[i].encode(pass, e, frame, context)
                    partEncode[i] += CACurrentMediaTime() - t0
                }
            } else {
                for p in parts { p.encode(pass, e, frame, context) }
            }
        }
        e.endEncoding()
        let wallEnded = CACurrentMediaTime()
        cpuEncode = wallEnded - encodeBegan
        if measureThreadCPU { threadEncode = Self.threadSeconds() - threadEncBegan }
        drawn = true
        rendered = Rendered(camera: camera, look: context.look, quality: context.quality, pixels: pixels,
                            isStored: targets.isStored, generation: context.generation, triangles: context.triangles, calls: context.calls,
                            moving: again || !settled || blend != 1 || goal != 1 || wait > 0 || context.pause != nil)
        if budget.isLow { context.soon(0.3) }
        follow(again || !settled)
        cpu = wallEnded - wallBegan
        numbers.add(cpu: cpu, gpu: gpu.ring.gpuTime, interval: step)
    }

    private func cover(_ all: Bool) {
        covers = all
        DispatchQueue.main.async { [covering] in covering(all) }
    }

    /// Into the map's own pass.
    func compose(_ e: any MTLRenderCommandEncoder) {
        guard drawn, let compose, let targets, let frame else { cpuCompose = 0; threadCompose = 0; return }
        let t0 = CACurrentMediaTime(), c0 = measureThreadCPU ? Self.threadSeconds() : 0
        let quality = context.quality, size = SIMD2(Float(targets.picture.width), Float(targets.picture.height))
        var part = part, soft = WorldSoftness(clip: frame.clip, part: part, size: size, focal: Float(frame.focal * frame.scale) * Float(quality.resolution),
                                              blend: Float(blend), taps: quality.isLight ? 8 : 20)
        var last = part - 0.5 / size
        e.setRenderPipelineState(compose)
        e.setDepthStencilState(gpu.always)
        e.setVertexBytes(&part, length: MemoryLayout<SIMD2<Float>>.stride, index: 0)
        e.setFragmentBytes(&soft, length: MemoryLayout<WorldSoftness>.stride, index: 0)
        e.setFragmentBytes(&last, length: MemoryLayout<SIMD2<Float>>.stride, index: 1)
        e.setFragmentTexture(targets.picture, index: 0)
        e.setFragmentTexture(targets.away, index: 1)
        e.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        context.draws += 1
        cpuCompose = CACurrentMediaTime() - t0
        if measureThreadCPU { threadCompose = Self.threadSeconds() - c0 }
    }

    /// The next frame: at once, or when the slowest of what moves is worth it.
    private var pausing: Task<Void, Never>?, hadTime = false
    private func follow(_ atOnce: Bool) {
        pausing?.cancel()
        pausing = nil
        hadTime = !atOnce
        if atOnce { wantsFrame(); return }
        guard let pause = context.pause else { return }
        pausing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(0.001, pause - 0.004)))
            if !Task.isCancelled { self?.wantsFrame() }
        }
    }
    /// When the world last was not seen.
    private var cameAt = 0.0

    // MARK: The camera

    /// Once the map stands still: where to put its middle and zoom, without an animation, so that the land in the middle of the
    /// screen is the map's middle and the picture stays as it is. nil: nothing to do.
    func rest(_ camera: MapCamera) -> WorldAnchor.Rest? { anchor.rest(camera) { self.context.height(at: $0) } }
    /// The most the map may tilt for the eye to stay above the land.
    func highest(_ camera: MapCamera) -> Double { anchor.highest(camera) { self.context.height(at: $0) } }
    /// The camera flies there: the land's height goes along in one curve.
    func fly(to p: CLLocationCoordinate2D, takes: Double) {
        if let h = context.height(at: p) { anchor.fly(to: h, at: CACurrentMediaTime(), takes: takes); wantsFrame() }
    }

    /// The system is short of memory.
    func shrink() {
        rendered = nil
        context.generation &+= 1
        parts.forEach { $0.shrink() }
        targets = nil
        free()
        // (what the frames on their way still read is free only after the last of them)
        let last = gpu.ring.frame
        freeing?.cancel()
        freeing = Task { [weak self] in
            for _ in 0..<40 {
                guard let self, gpu.ring.finished < last else { break }
                try? await Task.sleep(for: .milliseconds(25))
                if Task.isCancelled { return }
            }
            self?.free()
        }
    }
    private var freeing: Task<Void, Never>?
    private func free() {
        gpu.arena.sweep(finished: gpu.ring.finished)
        gpu.arena.shrink()
    }

    /// The map is flat: nothing more is loaded, and after a while what can be had again goes.
    private func left() {
        context.feed.rest()
        resting?.cancel()
        resting = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.restsAfter))
            if !Task.isCancelled, let self, blend == 0 { shrink() }
        }
    }
    private var resting: Task<Void, Never>?
    private static let restsAfter = 20.0

    func strain(_ s: Budget.Strain) { budget.strain = s }
    /// A finger holds the map: the camera stays where it is, and so does the land.
    func stop() { anchor.stop() }

    // MARK: What it draws into

    /// When a frame last was too much for the chip's own memory: for a while there is a copy outside of it, and less is drawn.
    private var overflowedAt = -Double.infinity
    private static let storesFor = 30.0

    private func targets(_ pixels: SIMD2<Int>) -> Targets? {
        let isStored = last - overflowedAt < Self.storesFor
        if let t = targets, t.picture.width == pixels.x, t.picture.height == pixels.y, t.isStored == isStored { return t }
        func texture(_ format: MTLPixelFormat, _ samples: Int, _ usage: MTLTextureUsage) -> (any MTLTexture)? {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: pixels.x, height: pixels.y, mipmapped: false)
            d.usage = usage
            d.storageMode = .private
            if samples > 1 {
                (d.textureType, d.sampleCount) = (.type2DMultisample, samples)
                // Never leaves the chip's own tiles: no memory at all, as long as the frame's triangles fit in there. (The simulator cannot do that.)
                #if !targetEnvironment(simulator)
                if !isStored { d.storageMode = .memoryless }
                #endif
            }
            return gpu.device.makeTexture(descriptor: d)
        }
        guard let c = texture(WorldGPU.colour, WorldGPU.samples, .renderTarget), let z = texture(WorldGPU.depth, WorldGPU.samples, .renderTarget),
              let p = texture(WorldGPU.colour, 1, [.renderTarget, .shaderRead]), let a = texture(WorldGPU.depth, 1, [.renderTarget, .shaderRead]) else { return nil }
        targets = Targets(colour: c, depth: z, picture: p, away: a, isStored: isStored)
        return targets
    }

    private func uniforms(_ f: WorldFrame, _ pixels: SIMD2<Float>) -> WorldUniforms {
        let l = context.look
        var u = WorldUniforms()
        u.clip = f.clip
        u.sun = SIMD4(l.sun, l.sunlight)
        u.sky = SIMD4(l.sky, 1)
        // (from high above, all of it is far away: what one looks at stays clear)
        u.haze = SIMD4(l.haze, max(l.hazeAway, Float(f.eye.z / max(0.2, cos(f.pitch * .pi / 180))) * 3.5))
        (u.wall, u.roof, u.edge) = (SIMD4(l.wall, 1), SIMD4(l.roof, 1), SIMD4(l.edge, 1))
        u.pixels = pixels
        // (seconds within the hour: a phone's small numbers)
        u.time = Float(f.time.truncatingRemainder(dividingBy: 3600))
        (u.eyeHeight, u.rise) = (Float(f.eye.z), Float(f.rise))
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
