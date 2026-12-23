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
    /// How high the land in a page is, as far as it was known when `land` was that old.
    private var heights: [TileKey: (Double, Double)] = [:]
    private var land = -1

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
    /// - Returns: whether another frame has to follow
    func prepare(_ frame: WorldFrame, _ world: WorldContext, _ store: LandStore) -> Bool {
        let kind: GroundMaker.Kind = world.look.satellite ? .photo : .map(dark: world.look.isDark)
        if self.kind != kind {
            self.kind = kind
            pages.clear()
            maker.clear()
        }
        if land != store.version {
            // (only what the last tile lies under is looked up again)
            if land == store.version - 1, let new = store.changed, heights.count < 2000 { heights = heights.filter { !GroundPages.rect($0.key).meets(new) } } else { heights.removeAll(keepingCapacity: true) }
            land = store.version
        }
        pages.choose(frame, sharp: sharp, count: world.gpu.ring.frame, bounds: kind.bounds, most: kind.last) { [self] k in
            if let h = heights[k] { return h }
            let r = GroundPages.rect(k), half = r.width / frame.anchor.metre / 2
            let middle = CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - (r.north + r.south)))) * 180 / .pi, longitude: (r.west + r.east) * 180 - 180)
            let h = half < 5000 ? store.height(at: middle) : nil
            let out = h.map { (max(150, $0 - half), min(4700, $0 + half)) } ?? (150, 4700)
            heights[k] = out
            return out
        }
        let again = maker.prepare(kind, pages.wishes, frame, world) || pages.moving
        write(frame, world)
        return again
    }

    /// Copies what is ready into its layers.
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        guard let texture else { return }
        // (one page of 1.1 MB is all a frame uploads)
        maker.hand(pages.wishes, world.gpu.ring) { key, buffer in
            guard let layer = pages.take(key, count: world.gpu.ring.frame), let e = commands.makeBlitCommandEncoder() else { return false }
            let n = GroundPages.full
            e.copy(from: buffer, sourceOffset: 0, sourceBytesPerRow: n * 4, sourceBytesPerImage: n * n * 4, sourceSize: MTLSize(width: n, height: n, depth: 1),
                   to: texture, destinationSlice: layer, destinationLevel: 0, destinationOrigin: MTLOrigin(x: 0, y: 0, z: 0))
            e.generateMipmaps(for: views[layer])
            e.endEncoding()
            pages.made(key, at: frame.time)
            return true
        }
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
}
