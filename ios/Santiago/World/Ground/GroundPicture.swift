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
    /// Four rotating page-lookup tables (32×32×14 r32Uint): only uploaded when `pages.table` changes, never overwriting one the GPU still reads.
    private var tables: [any MTLTexture] = [], tableTurn = 0
    private var uploadedCorners: [SIMD2<Int32>] = [], uploadedFinest = -1, uploadedStamp = 0, pageStamp = 1
    private var isMixed = false
    private let maker = GroundMaker()
    private var offset = 0
    /// What the pages show; nil: nothing yet.
    private var kind: GroundMaker.Kind?
    /// The page this frame copies, and its layer.
    private var coming: (key: TileKey, layer: Int)?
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
        let td = MTLTextureDescriptor()
        td.textureType = .type2DArray
        td.pixelFormat = .r32Uint
        (td.width, td.height, td.arrayLength, td.mipmapLevelCount) = (GroundPages.window, GroundPages.window, GroundPages.levels, 1)
        td.usage = .shaderRead
        td.storageMode = .shared
        tables = (0..<4).compactMap { _ in gpu.device.makeTexture(descriptor: td) }
        guard views.count == d.arrayLength, tables.count == 4, maker.build(gpu) else { throw CocoaError(.featureUnsupported) }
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
            isMixed = true
            pageStamp &+= 1
        }
        let ring = world.gpu.ring
        let lost = ring.lost()
        if !lost.isEmpty {
            for n in lost { pages.lost(n) }
            pageStamp &+= 1
        }
        // (the last frame was not drawn after all)
        if let c = coming { pages.leave(c.key); coming = nil; pageStamp &+= 1 }
        if heights.count > 4000 { heights.removeAll(keepingCapacity: true) }
        var left = isBusy ? 1 : Self.looks, late = false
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
        if isMixed, pages.wishes.isEmpty { isMixed = false; pageStamp &+= 1 }
        var again = maker.prepare(kind, pages.wishes, frame, world, isBusy: isBusy) || pages.moving || late
        // (its layer is taken before the table is written, so that this frame does not look for another page in it)
        if let next = maker.next(pages.wishes), let layer = pages.take(next.key, count: ring.frame) {
            (coming, again) = ((next.key, layer), true)
            pageStamp &+= 1
        }
        pages.fill(frame)
        uploadTableIfNeeded()
        write(frame, world)
        return again
    }

    private func uploadTableIfNeeded() {
        guard !tables.isEmpty else { return }
        let f = pages.finest
        let changed = pages.moving || uploadedStamp != pageStamp || uploadedFinest != f
            || uploadedCorners.count != pages.corners.count
            || (0...f).contains { uploadedCorners[$0] != pages.corners[$0] }
        guard changed else { return }
        tableTurn = (tableTurn + 1) & 3
        let tex = tables[tableTurn], side = GroundPages.window, rowBytes = side * 4, sliceBytes = side * rowBytes
        pages.table.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            let region = MTLRegionMake2D(0, 0, side, side)
            for l in 0...f {
                tex.replace(region: region, mipmapLevel: 0, slice: l, withBytes: base + l * sliceBytes, bytesPerRow: rowBytes, bytesPerImage: sliceBytes)
            }
        }
        uploadedCorners = pages.corners
        uploadedFinest = f
        uploadedStamp = pages.moving ? 0 : pageStamp
    }

    /// Copies what is ready into its layers.
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        // (one page of 1.1 MB is all a frame uploads)
        guard let texture, let (key, layer) = coming, let next = maker.next(pages.wishes), next.key == key, let e = commands.makeBlitCommandEncoder() else { return }
        let n = GroundPages.full
        e.copy(from: next.buffer, sourceOffset: 0, sourceBytesPerRow: n * 4, sourceBytesPerImage: n * n * 4, sourceSize: MTLSize(width: n, height: n, depth: 1),
               to: texture, destinationSlice: layer, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
        e.generateMipmaps(for: views[layer])
        e.endEncoding()
        coming = nil
        maker.sent(world.gpu.ring.frame)
        pages.made(key, at: frame.time, count: world.gpu.ring.frame)
        pageStamp &+= 1
    }

    private func write(_ frame: WorldFrame, _ world: WorldContext) {
        let head = MemoryLayout<GroundShader.Head>.stride, levels = GroundPages.levels * MemoryLayout<GroundShader.Level>.stride
        guard let room = world.gpu.ring.room(head + levels, of: UInt8.self) else { return }
        offset = room.offset
        let to = UnsafeMutableRawPointer(room.values)
        var h = GroundShader.Head()
        h.plain = world.look.isDark ? SIMD4(WorldLook.rgb(0x151515), 1) : SIMD4(WorldLook.rgb(0xF8F8F8), 1)
        let near = GroundPages.distance(frame, sharp: sharp * pages.strain)
        h.near = Float(near / Double(1 << GroundPages.first))
        h.finest = Int32(pages.finest)
        h.high = Float(frame.eye.z + frame.shift * frame.rise)
        // (the land and its pictures end some way beyond the border: there it goes over into the air)
        let ends = kind.map { $0.bounds.common(LandGrid.ends) } ?? LandGrid.ends, a = frame.anchor
        h.ends = SIMD4<Float>(SIMD4((ends.west - a.x) / a.metre - frame.eye.x, (a.y - ends.south) / a.metre - frame.eye.y, (ends.east - a.x) / a.metre - frame.eye.x, (a.y - ends.north) / a.metre - frame.eye.y))
        if let texture { h.pages = texture.gpuResourceID }
        if !tables.isEmpty { h.table = tables[tableTurn].gpuResourceID }
        to.storeBytes(of: h, as: GroundShader.Head.self)
        let l = (to + head).bindMemory(to: GroundShader.Level.self, capacity: GroundPages.levels)
        let x = frame.anchor.x + frame.eye.x * frame.anchor.metre, y = frame.anchor.y - frame.eye.y * frame.anchor.metre
        for i in 0..<GroundPages.levels {
            let n = Double(1 << (GroundPages.first + i)), c = pages.corners[i]
            l[i] = GroundShader.Level(corner: c, eye: SIMD2(Float(x * n - Double(c.x)), Float(y * n - Double(c.y))), scale: Float(frame.anchor.metre * n))
        }
    }

    func bufferAddress(_ gpu: WorldGPU) -> UInt64 { gpu.ring.buffer.gpuAddress + UInt64(offset) }

    func useResources(_ e: any MTLRenderCommandEncoder) {
        if let texture { e.useResource(texture, usage: .read, stages: [.vertex, .fragment]) }
        if !tables.isEmpty { e.useResource(tables[tableTurn], usage: .read, stages: [.vertex, .fragment]) }
    }

    func bind(_ e: any MTLRenderCommandEncoder, _ gpu: WorldGPU) {
        e.setFragmentTexture(texture, index: 0)
        e.setVertexTexture(texture, index: 0)
        if !tables.isEmpty {
            let t = tables[tableTurn]
            e.setFragmentTexture(t, index: 1)
            e.setVertexTexture(t, index: 1)
        }
        e.setVertexBuffer(gpu.ring.buffer, offset: offset, index: 1)
        e.setFragmentBuffer(gpu.ring.buffer, offset: offset, index: 1)
    }

    /// The pages stay as they are (their memory is fixed); what is only on its way goes.
    func shrink() { maker.clear() }

    /// Seconds the pages took to make, in the background.
    var took: [Double] { maker.took }
    var numbers: (wanted: Int, missing: Int, strain: Double) { (pages.wanted, pages.wishes.count, pages.strain) }
}
