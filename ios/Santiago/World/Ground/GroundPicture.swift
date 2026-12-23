import CoreLocation
import Foundation
import Metal
import simd

/// The ground's picture: a fixed number of pages in one texture array, and the table that says where each is (`GroundPages`). The land and the roofs read
/// it through `GroundShader`.
final class GroundPicture {
    /// Pixels of the screen a pixel of the ground may cover.
    var sharp = 2.0
    /// Bytes of all pages, taken at the start.
    let memory: Int

    private(set) var pages: GroundPages
    private var texture: (any MTLTexture)?
    private var views: [any MTLTexture] = []
    private let maker = GroundMaker()
    private var offset = 0
    /// What the pages show; nil: nothing yet.
    private var kind: GroundMaker.Kind?
    /// The pages this frame copies, and their layers.
    private var coming: [(key: TileKey, layer: Int)] = []
    /// How high the land in a page is, and how old what was known of it then. A few are looked up again in each frame, and until its turn a page has what it had.
    private var heights: [TileKey: (low: Double, high: Double, version: Int)] = [:]
    static let looks = 6

    init(memory: Int = 48 << 20) {
        self.memory = memory
        pages = GroundPages(count: memory / GroundPages.bytes)
    }

    func build(_ gpu: WorldGPU) throws {
        let d = MTLTextureDescriptor()
        d.textureType = .type2DArray
        d.pixelFormat = .bgra8Unorm
        (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (GroundPages.full, GroundPages.full, pages.layers.count, 4)
        d.usage = [.shaderRead, .renderTarget]
        d.storageMode = .private
        guard let t = gpu.device.makeTexture(descriptor: d) else { throw CocoaError(.featureUnsupported) }
        t.label = "Ground"
        views = (0..<d.arrayLength).compactMap { t.makeTextureView(pixelFormat: d.pixelFormat, textureType: .type2D, levels: 0..<4, slices: $0..<$0 + 1) }
        guard views.count == d.arrayLength, maker.build(gpu) else { throw CocoaError(.featureUnsupported) }
        texture = t
    }

    /// - Parameters:
    ///   - store: whose heights say where a page is
    ///   - isBusy: the land asks for tiles in this frame: what can wait does, so that not all of it falls into one
    /// - Returns: whether another frame has to follow
    func prepare(_ frame: WorldFrame, _ world: WorldContext, _ store: LandStore, isBusy: Bool = false) -> Bool {
        let kind: GroundMaker.Kind = world.look.satellite ? .photo : .map(dark: world.look.isDark, decks: world.decks != nil)
        if self.kind != kind {
            self.kind = kind
            // (what is there stays until the new picture has come, page by page)
            pages.show(kind.look)
            maker.clear(keeping: true)
        }
        let ring = world.gpu.ring
        for n in ring.lost() { pages.lost(n) }
        // (the last frame was not drawn after all)
        if !coming.isEmpty {
            for c in coming { pages.leave(c.key) }
            coming.removeAll(keepingCapacity: true)
        }
        if heights.count > 4000 { heights.removeAll(keepingCapacity: true) }
        var left = isBusy ? 1 : (WorldLoadMode.legacy ? Self.looks : 16), late = false
        let version = store.version, metre = frame.anchor.metre
        pages.choose(frame, sharp: sharp, count: ring.frame, bounds: kind.bounds, most: kind.last) { [self] k in
            let old = heights[k]
            if let old, old.version == version { return (old.low, old.high) }
            let r = GroundPages.rect(k), half = r.width / metre / 2
            guard half < 5000 else { return (150, 4700) }
            if left == 0 {
                late = true
                // (one that was never looked up lies within what is above it)
                return old.map { ($0.low, $0.high) } ?? heights[GroundPages.parent(k)].map { ($0.low, $0.high) } ?? (150, 4700)
            }
            left -= 1
            let middle = CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - (r.north + r.south)))) * 180 / .pi, longitude: (r.west + r.east) * 180 - 180)
            let out = store.height(at: middle).map { (max(150, $0 - half), min(4700, $0 + half)) } ?? (150, 4700)
            heights[k] = (out.0, out.1, version)
            return out
        }
        var again = maker.prepare(kind, pages.wishes, frame, world, isBusy: isBusy) || pages.moving || late
        // (its layers are taken before the table is written, so that this frame does not look for another page in them)
        let maxBlits = WorldLoadMode.legacy ? 1 : (world.quality == Budget.steps[0] ? 4 : 1)
        for item in maker.nextBatch(pages.wishes, upTo: maxBlits) {
            guard let layer = pages.take(item.key, count: ring.frame) else { break }
            coming.append((item.key, layer))
            again = true
        }
        pages.fill(frame)
        write(frame, world)
        return again
    }

    /// Copies what is ready into its layers.
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        guard let texture, !coming.isEmpty, let e = commands.makeBlitCommandEncoder() else { return }
        let n = GroundPages.full, count = world.gpu.ring.frame
        for (key, layer) in coming {
            guard let next = maker.next(pages.wishes), next.key == key else { pages.leave(key); continue }
            e.copy(from: next.buffer, sourceOffset: 0, sourceBytesPerRow: n * 4, sourceBytesPerImage: n * n * 4, sourceSize: MTLSize(width: n, height: n, depth: 1),
                   to: texture, destinationSlice: layer, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            e.generateMipmaps(for: views[layer])
            maker.sent(count)
            pages.made(key, at: frame.time, count: count)
        }
        e.endEncoding()
        coming.removeAll(keepingCapacity: true)
    }

    private func write(_ frame: WorldFrame, _ world: WorldContext) {
        let head = MemoryLayout<GroundShader.Head>.stride, levels = GroundPages.levels * MemoryLayout<GroundShader.Level>.stride, table = pages.table.count * 4
        guard let room = world.gpu.ring.room(head + levels + table, of: UInt8.self) else { return }
        offset = room.offset
        let to = UnsafeMutableRawPointer(room.values)
        var h = GroundShader.Head()
        h.plain = world.look.isDark ? SIMD4(WorldLook.rgb(0x151515), 1) : SIMD4(WorldLook.rgb(0xF8F8F8), 1)
        h.near = Float(pages.near / Double(1 << GroundPages.first))
        h.finest = Int32(pages.finest)
        h.high = Float(frame.eye.z + frame.shift * frame.rise)
        // (the land and its pictures end some way beyond the border: there it goes over into the air)
        let ends = kind.map { $0.bounds.common(LandGrid.ends) } ?? LandGrid.ends, a = frame.anchor
        h.ends = SIMD4<Float>(SIMD4((ends.west - a.x) / a.metre - frame.eye.x, (a.y - ends.south) / a.metre - frame.eye.y, (ends.east - a.x) / a.metre - frame.eye.x, (a.y - ends.north) / a.metre - frame.eye.y))
        to.storeBytes(of: h, as: GroundShader.Head.self)
        let l = (to + head).bindMemory(to: GroundShader.Level.self, capacity: GroundPages.levels)
        let x = frame.anchor.x + frame.eye.x * frame.anchor.metre, y = frame.anchor.y - frame.eye.y * frame.anchor.metre
        for i in 0..<GroundPages.levels {
            let n = Double(1 << (GroundPages.first + i)), c = pages.corners[i]
            l[i] = GroundShader.Level(corner: c, eye: SIMD2(Float(x * n - Double(c.x)), Float(y * n - Double(c.y))), scale: Float(frame.anchor.metre * n))
        }
        pages.table.withUnsafeBytes { (to + head + levels).copyMemory(from: $0.baseAddress!, byteCount: table) }
    }

    func bind(_ e: any MTLRenderCommandEncoder, _ gpu: WorldGPU) {
        e.setFragmentTexture(texture, index: 0)
        e.setVertexTexture(texture, index: 0)
        e.setVertexBuffer(gpu.ring.buffer, offset: offset, index: 1)
        e.setFragmentBuffer(gpu.ring.buffer, offset: offset, index: 1)
    }

    /// The pages stay as they are (their memory is fixed); what is only on its way goes.
    func shrink() { maker.clear() }

    /// Seconds the pages took to make, in the background.
    var took: [Double] { maker.took }
    var numbers: (wanted: Int, missing: Int, strain: Double) { (pages.wanted, pages.wishes.count, pages.strain) }
    var isSettled: Bool { pages.wishes.isEmpty && !maker.isBusy }
    func activeKeys(at frame: Int) -> Set<TileKey> { Set(pages.layers.compactMap { p in guard let p, p.born != nil, p.used == frame else { return nil }; return p.key }) }
}
