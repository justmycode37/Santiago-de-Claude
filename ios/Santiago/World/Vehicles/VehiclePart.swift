import CoreGraphics
import CoreLocation
import Foundation
import Metal
import QuartzCore
import simd

/// Who knows the vehicles, for the world. Times are the system's clock (`CACurrentMediaTime`).
protocol WorldVehicles: AnyObject {
    /// Whether there are any to be shown now.
    var isOn: Bool { get }
    /// How strongly all of them are seen at a zoom.
    func strength(at zoom: Double) -> Double
    /// Where they are at `time`, up to `reach` metres round a place. Worked out away from the main thread.
    /// - Parameter isNear: with their parts, and where they go if `hasSigns`; else only dots
    func vehicles(at time: Double, round: CLLocationCoordinate2D, reach: Double, isNear: Bool, hasSigns: Bool) async -> [WorldVehicle]
    /// A dot, a badge or a sign, and its size in points.
    func picture(_ name: String, dark: Bool) -> (image: CGImage, size: CGSize)?
}

/// The vehicles, on the flat map and on the tilted one. Twice a second all of them are worked out for a moment ahead; in between
/// the graphics chip moves them, and a frame has nothing to do but to say what time it is.
final class VehiclePart: WorldPart {
    weak var source: (any WorldVehicles)? { didSet { if source !== oldValue { stop(); wake() } } }
    private(set) var moves = VehicleMoves()

    private weak var world: WorldContext?
    private var solid: (any MTLRenderPipelineState)?, glass: (any MTLRenderPipelineState)?, hidden: (any MTLRenderPipelineState)?, flat: (any MTLRenderPipelineState)?, written: (any MTLRenderPipelineState)?
    private var shape: (any MTLBuffer)?, corners: (any MTLBuffer)?
    private var atlas: VehicleAtlas?

    /// What is drawn, made new with each moment: three buffers of each kind in turn, so that none is written while it is read.
    private struct Batch { var cars: (any MTLBuffer)?, words: (any MTLBuffer)?, solid = 0, all = 0, hidden = 0, written = 0, origin = LocalFrame(CLLocationCoordinate2D()), height = 0.0 }
    private var batches = [Batch(), Batch(), Batch()], turn = 0
    private var batch: Batch { batches[turn] }
    /// The badges and signs seen at the first moment and at the second.
    private var said: (was: Set<String>, now: Set<String>) = ([], [])
    private var spoken: [(vehicle: String, place: VehicleWords.Place)] = [], seen: WorldFrame?
    /// What of the map's own goes before the vehicles' words: boxes in points of its view. And: these have been chosen anew, or have moved.
    var first: () -> [CGRect] = { [] }, chose: () -> Void = {}
    private struct Style: Equatable { var isNear: Bool, hasSigns: Bool, isDark: Bool, isTilted: Bool }
    private var style: Style?
    private var moving = VehicleShader.Moving()
    /// Which of the two shapes is drawn: the round one where a train is wide enough to show it.
    private var detail: Range<Int> { (seen?.zoom ?? 0) >= Self.full ? VehicleShader.near : VehicleShader.shape.simple }
    private var worker: Task<Void, Never>?
    private var view: (middle: CLLocationCoordinate2D, reach: Double, style: Style)?
    private var seenAt = -Double.infinity
    private var next: (list: [WorldVehicle], time: Double)?

    /// From which zoom they are drawn true to size, their badges at full size, and where they go.
    static let near = 15.0, full = 16.0, signs = 17.0

    func build(_ gpu: WorldGPU) async throws {
        let l = try await gpu.library(VehicleShader.source)
        solid = try await gpu.pipeline(l, "vehicleVertex", "vehicleFragment")
        glass = try await gpu.pipeline(l, "vehicleVertex", "vehicleGlass", blend: .over)
        hidden = try await gpu.pipeline(l, "vehicleVertex", "vehicleHidden", blend: .over)
        flat = try await gpu.pipeline(l, "flatVertex", "flatFragment", blend: .over, into: .map)
        written = try await gpu.pipeline(l, "wordsVertex", "wordsFragment", blend: .over, into: .map)
        let s = VehicleShader.shape
        shape = gpu.device.makeBuffer(bytes: s.points, length: s.points.count * 16, options: .storageModeShared)
        corners = gpu.device.makeBuffer(bytes: s.triangles, length: s.triangles.count * 2, options: .storageModeShared)
        atlas = VehicleAtlas(gpu.device)
        guard shape != nil, corners != nil, atlas != nil else { throw CocoaError(.featureUnsupported) }
        isBuilt = true
    }
    /// It can draw: until then the map shows the vehicles itself.
    private(set) var isBuilt = false

    var drawsFlat: Bool { isBuilt && source?.isOn == true }

    // MARK: What is seen

    func prepare(_ frame: WorldFrame, _ world: WorldContext) -> Bool {
        (self.world, seen) = (world, frame)
        guard isBuilt, let source, source.isOn else { if moves.to != nil { stop() }; return false }
        let strength = source.strength(at: frame.zoom)
        guard strength > 0 else {
            moving.strength = 0
            if !spoken.isEmpty { spoken = []; chose() }
            return false
        }
        let now = frame.time, height = Double(frame.size.height), away = simd_length(frame.metres(frame.middle, height: frame.shift) - frame.eye)
        // (tilted one looks further: up to where a train is a few points long)
        let reach = away / frame.focal * height * (frame.pitch > 20 ? 3 : 1.2)
        let now_ = Style(isNear: frame.zoom >= Self.near, hasSigns: frame.zoom >= Self.signs, isDark: world.look.isDark && !world.look.satellite, isTilted: frame.pitch > WorldFrame.flat)
        view = (frame.middle, reach, now_)
        seenAt = now
        if worker == nil { wake() }

        var isNew = style != now_, hasMoved = false
        if isNew, style?.isDark != now_.isDark { atlas?.clear() }
        style = now_
        if let n = next {
            next = nil
            moves.next(posed(n.list, world, now_), at: n.time, now: now)
            (isNew, hasMoved) = (true, true)
        }
        let share = moves.share(now), pace = moves.fastest * frame.focal / max(away, 1)
        moving = VehicleShader.Moving(share: Float(share), strength: Float(strength), blend: 0, focal: Float(frame.focal), least: Float(5 + min(max((frame.zoom - Self.near) * 1.5, 0), 3)),
                                      scale: Float(now_.isNear ? (frame.zoom >= Self.full ? 1 : 0.85) : min(1, max(0.6, 1 - 0.3 * (Self.near - frame.zoom)))),
                                      size: SIMD2(Float(frame.size.width), Float(height)))
        if isNew { fill(frame, world, now_, isNew: hasMoved) }
        world.triangles += (batch.all + batch.hidden) * detail.count / 3
        world.calls += [batch.solid, batch.all - batch.solid, batch.hidden].count { $0 > 0 }
        if moves.isMoving, share < 1 + VehicleMoves.over, let pause = VehicleMoves.pause(pace: max(pace, share < 1 ? 1 : 0)) { world.soon(pause) }
        return false
    }

    /// Works out the next moment, as long as somebody looks: a little before it is needed.
    private func wake() {
        guard worker == nil, source != nil, isBuilt else { return }
        worker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let source, let view, CACurrentMediaTime() - seenAt < 30, source.isOn else { break }
                let now = CACurrentMediaTime(), at = max(now, moves.to?.time ?? now) + VehicleMoves.span
                let list = await source.vehicles(at: at, round: view.middle, reach: view.reach, isNear: view.style.isNear, hasSigns: view.style.hasSigns)
                guard !Task.isCancelled else { return }
                next = (list, at)
                world?.feed.arrived()
                try? await Task.sleep(for: .seconds(max(0.05, at - VehicleMoves.span * 0.4 - CACurrentMediaTime())))
            }
            self?.worker = nil
        }
    }

    /// The vehicles have changed, or are shown again.
    func changed() { world?.feed.arrived() }

    private func stop() {
        worker?.cancel()
        worker = nil
        next = nil
        moves.clear()
        said = ([], [])
        if !spoken.isEmpty { spoken = []; chose() }
        batches = batches.map { var b = $0; (b.solid, b.all, b.hidden, b.written) = (0, 0, 0, 0); return b }
    }

    func shrink() { atlas?.clear(); style = nil }

    /// The boxes of the badges and signs seen, where they are this moment.
    var labels: [CGRect] {
        guard drawsFlat, moving.strength > 0, let f = seen else { return [] }
        let now = CACurrentMediaTime(), view = CGRect(origin: .zero, size: f.size)
        return spoken.compactMap { s in
            var p = s.place
            if let at = moves.spot(of: s.vehicle, at: now) { (p.at, p.up) = (at.place, at.up) }
            return p.box(f, least: Double(moving.least), scale: Double(moving.scale)).flatMap { $0.intersects(view) ? $0 : nil }
        }
    }

    /// Where one is drawn now.
    func place(of id: String) -> CLLocationCoordinate2D? { moves.spot(of: id, at: CACurrentMediaTime())?.place }

    /// On the land as it is known now. On the flat map nobody sees a height, and none is looked up.
    private func posed(_ list: [WorldVehicle], _ world: WorldContext, _ s: Style) -> [VehicleMoves.Posed] {
        list.map { v in
            guard s.isTilted else { return VehicleMoves.Posed(v: v, ups: Array(repeating: .zero, count: v.cars.count), up: 0) }
            var before: Float = 0
            func up(_ p: CLLocationCoordinate2D, _ toward: SIMD2<Double>) -> Float {
                guard let w = world.way(at: p, toward: toward, on: v.onRails ? .rail : .road) else { return 0 }
                before = max(before, w.before)
                return Float(w.height)
            }
            // (a part begins where the one behind it ends, give or take the joint)
            var raw: [Float] = [], along = [0.0]
            for c in v.cars {
                let part = LocalFrame(c.rear).metres(c.front)
                if raw.isEmpty { raw.append(up(c.rear, part)) }
                raw.append(up(c.front, part))
                along.append(along[along.count - 1] + simd_length(part))
            }
            let way = VehicleMoves.eased(raw, along: along, steepest: v.steepest), ups = v.cars.indices.map { SIMD2(way[$0], way[$0 + 1]) }
            return VehicleMoves.Posed(v: v, ups: ups, up: v.cars.isEmpty ? up(v.place, .zero) : (ups[v.cars.count / 2].x + ups[v.cars.count / 2].y) / 2, before: before)
        }
    }

    // MARK: What is drawn

    private func fill(_ frame: WorldFrame, _ world: WorldContext, _ s: Style, isNew: Bool) {
        guard let to = moves.to, let atlas else { return }
        let origin = frame.anchor, height = frame.shift, device = world.gpu.device
        turn = (turn + 1) % batches.count
        var b = batches[turn]
        func write<T>(_ list: [T], _ buffer: inout (any MTLBuffer)?) {
            let size = list.count * MemoryLayout<T>.stride
            if (buffer?.length ?? 0) < size { buffer = device.makeBuffer(length: max(16_384, size * 3 / 2), options: .storageModeShared) }
            if size > 0 { list.withUnsafeBytes { buffer?.contents().copyMemory(from: $0.baseAddress!, byteCount: size) } }
        }
        let cars = moves.cars(round: origin, height: height, dark: s.isDark)
        write(cars.all, &b.cars)
        (b.solid, b.all, b.hidden, b.origin, b.height) = (cars.solid, cars.all.count - cars.hidden, cars.hidden, origin, height)

        // Words: the chosen one's last, so that they lie on top. Tilted, trains side by side stand close: no two words lie over each other.
        struct Word { var id: String, over = "", isChosen: Bool, vehicle: String, place: VehicleWords.Place, lift: Float, isOn: Float, at: SIMD4<Float>, up: SIMD4<Float>, art: VehicleAtlas.Art, alpha: SIMD2<Float> }
        var badges: [Word] = [], signs: [Word] = []
        func xy(_ p: CLLocationCoordinate2D) -> SIMD2<Float> { SIMD2<Float>(origin.metres(p)) }
        for (id, p) in to.all.sorted(by: { ($0.value.v.isChosen ? 1 : 0, $0.key) < ($1.value.v.isChosen ? 1 : 0, $1.key) }) {
            let a = moves.from?.all[id] ?? p, v = p.v, name = s.isNear || v.isChosen ? v.badge : v.dot
            guard !name.isEmpty, let art = atlas.find(name, dark: s.isDark, { source?.picture($0, dark: s.isDark) }) else { continue }
            func word(_ kind: String, _ art: VehicleAtlas.Art, lift: Float, isOn: Float) -> Word {
                let place = VehicleWords.Place(at: v.place, up: Double(p.up), height: v.height, width: v.width, isOn: isOn > 0, size: CGSize(width: Double(art.size.x), height: Double(art.size.y)), lift: Double(lift))
                return Word(id: kind + id, isChosen: v.isChosen, vehicle: id, place: place, lift: lift, isOn: isOn, at: SIMD4(lowHalf: xy(a.v.place), highHalf: xy(v.place)),
                            up: SIMD4(a.up - Float(height), p.up - Float(height), Float(v.height), Float(v.width / 2)), art: art, alpha: SIMD2(Float(a.v.wordsAlpha), Float(v.wordsAlpha)))
            }
            badges.append(word("badge ", art, lift: 4 + art.size.y / 2, isOn: s.isNear && !v.cars.isEmpty ? 0 : 1))
            guard s.hasSigns, v.wordsAlpha > 0, !v.sign.isEmpty, let sign = atlas.find(v.sign, dark: s.isDark, { source?.picture($0, dark: s.isDark) }) else { continue }
            var w = word("sign ", sign, lift: 4 + art.size.y + 2 + sign.size.y / 2, isOn: 0)
            w.over = "badge " + id
            signs.append(w)
        }
        func label(_ w: Word) -> VehicleWords.Label? {
            w.place.box(frame, least: Double(moving.least), scale: Double(moving.scale)).map { .init(id: w.id, box: $0, isFirst: w.isChosen, over: w.over) }
        }
        if isNew { said.was = said.now }
        said.now = VehicleWords.free(badges.compactMap(label), signs.compactMap(label), shown: said.was, allBadges: !(s.isTilted && s.isNear), taken: first())
        let had = !spoken.isEmpty
        spoken = (badges + signs).filter { said.now.contains($0.id) && $0.alpha.y > 0 }.map { ($0.vehicle, $0.place) }
        if had || !spoken.isEmpty, !isNew || said.now != said.was || moves.isMoving { chose() }
        let words = (badges + signs).filter { said.was.contains($0.id) || said.now.contains($0.id) }.map { w in
            VehicleShader.Words(at: w.at, up: w.up, uv: w.art.uv, box: SIMD4(w.art.size.x, w.art.size.y, w.lift, w.isOn),
                                alpha: SIMD4(said.was.contains(w.id) ? w.alpha.x : 0, said.now.contains(w.id) ? w.alpha.y : 0, 0, 0))
        }
        write(words, &b.words)
        b.written = words.count
        batches[turn] = b
    }

    private func bind(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ blend: Float) {
        var place = frame.place(batch.origin, height: batch.height), m = moving
        m.blend = blend
        e.setVertexBytes(&place, length: MemoryLayout<WorldPlace>.stride, index: 2)
        e.setVertexBytes(&m, length: MemoryLayout<VehicleShader.Moving>.stride, index: 4)
    }

    func encode(_ pass: WorldPass, _ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext) {
        guard moving.strength > 0, let shape, let corners, let cars = batch.cars, let solid, let glass, let hidden else { return }
        // (while all of them fade, all are seen through)
        let n = moving.strength < 1 ? 0 : batch.solid
        let range = pass == .solid ? 0..<n : pass == .glass ? n..<batch.all : 0..<0
        let through = pass == .glass ? batch.hidden : 0
        guard !range.isEmpty || through > 0 else { return }
        bind(e, frame, 1)
        e.setVertexBuffer(cars, offset: 0, index: 3)
        e.setVertexBuffer(shape, offset: 0, index: 5)
        func draw(_ range: Range<Int>, _ state: any MTLRenderPipelineState) {
            guard !range.isEmpty else { return }
            e.setRenderPipelineState(state)
            e.drawIndexedPrimitives(type: .triangle, indexCount: detail.count, indexType: .uint16, indexBuffer: corners, indexBufferOffset: detail.lowerBound * 2,
                                    instanceCount: range.count, baseVertex: 0, baseInstance: range.lowerBound)
        }
        draw(range, pass == .solid ? solid : glass)
        guard through > 0 else { return }
        e.setDepthStencilState(world.gpu.behind)
        draw(batch.all..<batch.all + through, hidden)
        e.setDepthStencilState(world.gpu.tested)
    }

    func over(_ e: any MTLRenderCommandEncoder, _ frame: WorldFrame, _ world: WorldContext, blend: Double) {
        guard moving.strength > 0, let flat, let written, let atlas, source?.isOn == true else { return }
        bind(e, frame, Float(blend))
        if blend < 1, let cars = batch.cars, batch.all > 0 {
            e.setRenderPipelineState(flat)
            e.setVertexBuffer(cars, offset: 0, index: 3)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.all)
        }
        guard let words = batch.words, batch.written > 0 else { return }
        e.setRenderPipelineState(written)
        e.setVertexBuffer(words, offset: 0, index: 3)
        e.setFragmentTexture(atlas.texture, index: 0)
        e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: batch.written)
    }
}

/// The dots, badges and signs in one picture. Full, it starts afresh: what is still seen is drawn anew at the next moment.
final class VehicleAtlas {
    struct Art { var uv: SIMD4<Float>, size: SIMD2<Float> }

    private static let side = 1024
    private let device: any MTLDevice
    private(set) var texture: any MTLTexture
    private var arts: [String: Art?] = [:]
    private var x = 0, y = 0, tall = 0

    init?(_ device: any MTLDevice) {
        guard let t = Self.make(device) else { return nil }
        (self.device, texture) = (device, t)
    }

    private static func make(_ device: any MTLDevice) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
        d.storageMode = .shared
        d.usage = .shaderRead
        return device.makeTexture(descriptor: d)
    }

    func clear() {
        // (another picture: the last frame may still read this one)
        if !arts.isEmpty, let t = Self.make(device) { texture = t }
        (arts, x, y, tall) = ([:], 0, 0, 0)
    }

    func find(_ name: String, dark: Bool, _ picture: (String) -> (image: CGImage, size: CGSize)?) -> Art? {
        if let hit = arts[name] { return hit }
        guard let p = picture(name) else { arts[name] = .some(nil); return nil }
        let w = p.image.width, h = p.image.height
        guard w > 0, h > 0, w < Self.side, h < Self.side else { arts[name] = .some(nil); return nil }
        if x + w > Self.side { (x, y, tall) = (0, y + tall + 1, 0) }
        if y + h > Self.side { clear() }
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        guard let c = CGContext(data: &bytes, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.draw(p.image, in: CGRect(x: 0, y: 0, width: w, height: h))
        texture.replace(region: MTLRegionMake2D(x, y, w, h), mipmapLevel: 0, withBytes: bytes, bytesPerRow: w * 4)
        let s = Float(Self.side), art = Art(uv: SIMD4(Float(x), Float(y), Float(w), Float(h)) / s, size: SIMD2(Float(p.size.width), Float(p.size.height)))
        arts[name] = art
        (x, tall) = (x + w + 1, max(tall, h))
        return art
    }
}
