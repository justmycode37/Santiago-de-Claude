import Metal
import simd

/// The models of the vehicles that are in the picture: read, unpacked and copied to the graphics chip in the background, and given back when nobody has seen them for a while.
/// Until one is there its cars are drawn as plain grey shapes.
final class TrafficModels {
    typealias Files = @Sendable (_ name: String) -> Data?

    /// A car as the shaders know it: `Car` there.
    struct Car: BitwiseCopyable {
        /// Where its faces are in the page: left, top, right, bottom; all 0: it has none of its own.
        var side = SIMD4<Float>(), left = SIMD4<Float>(), front = SIMD4<Float>(), rear = SIMD4<Float>(), roof = SIMD4<Float>()
        /// Length, width, height, and how high its floor is.
        var size = SIMD4<Float>()
        /// What joins it to the next: its width, from which height to which; and how far its front leans back.
        var join = SIMD4<Float>()
        /// Its page, below 0: not there yet; since when it is (`WorldUniforms.time`).
        var page: Float = -1, born: Float = 0, a: Float = 0, b: Float = 0
    }
    /// One level of a car in its kind's buffer.
    struct Level { var corners: Int, numbers: Int, count: Int }

    final class Kind {
        let file: String
        /// Its cars by their numbers in the fleet, in the file's order once that is read.
        var cars: [Int], names: [String]
        enum State { case none, loading, copying, there, broken }
        var state = State.none
        fileprivate(set) var slice: WorldArena.Slice?
        fileprivate var pages: [Int] = [], waiting: [[UInt8]] = [], head: VehicleModel.Head?
        fileprivate var seen = 0.0, tried = -Double.infinity
        /// The frames that copied its pages.
        fileprivate var made: [Int] = []
        /// Since when its colours come up; nil: they are there.
        fileprivate var born: Double?
        init(file: String) { (self.file, cars, names) = (file, [], []) }
    }

    private let files: Files
    private(set) var kinds: [Kind] = []
    /// For each car of the fleet its kind, and its two levels once they are there.
    private(set) var kindOf: [Int] = [], levels: [(near: Level, middle: Level)?] = []
    private var cars: [Car] = []
    private(set) var table: (any MTLBuffer)?
    private(set) var texture: (any MTLTexture)?
    /// Stands in for it as long as there is none.
    private(set) var blank: (any MTLTexture)?
    private var isStale = true
    /// Which layers of the texture are taken, and those given back that a frame on its way may still read.
    private var taken: [Bool] = [], leaving: [(layer: Int, frame: Int)] = []
    private var staging: [(buffer: any MTLBuffer, frame: Int)] = []
    /// How many lost frames it knows of (`WorldRing.lost`), and which one copied the texture into a larger one.
    private var told = 0, moved = 0
    private weak var gpu: WorldGPU?

    /// Layers at first and at most: one is 0.6 MB, and holds a whole tram or some coaches of a train.
    private static let first = 12, most = 60
    /// Seconds after which what nobody sees goes when its room is wanted.
    private static let idle = 6.0

    init(files: @escaping Files = TrafficModels.bundled) { self.files = files }

    nonisolated static let bundled: Files = { name in
        #if DEBUG
        if let r = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"] { return try? Data(contentsOf: URL(fileURLWithPath: r).deletingLastPathComponent().appending(path: "Vehicles/\(name).svm"), options: .alwaysMapped) }
        #endif
        let url = Bundle.main.url(forResource: name, withExtension: "svm", subdirectory: "Vehicles") ?? Bundle.main.url(forResource: name, withExtension: "svm")
        return url.flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }
    }

    func build(_ gpu: WorldGPU, roster: VehicleRoster?) {
        self.gpu = gpu
        let d = MTLTextureDescriptor()
        (d.textureType, d.pixelFormat, d.usage) = (.type2DArray, .rgba8Unorm, .shaderRead)
        blank = gpu.device.makeTexture(descriptor: d)
        guard let roster, gpu.device.supportsFamily(.apple2) else { return }
        var by: [String: Int] = [:]
        for (n, c) in roster.cars.enumerated() {
            let file = c.file, k = by[file] ?? kinds.count
            if k == kinds.count { by[file] = k; kinds.append(Kind(file: file)) }
            kinds[k].cars.append(n)
            kinds[k].names.append(String(c.id.dropFirst(file.count + 1)))
            kindOf.append(k)
            cars.append(Car(size: SIMD4(Float(c.length), Float(c.width), Float(c.height), 0.4)))
        }
        levels = Array(repeating: nil, count: cars.count)
        write()
    }

    private func make(_ layers: Int) -> (any MTLTexture)? {
        let d = MTLTextureDescriptor()
        (d.textureType, d.pixelFormat, d.usage, d.storageMode) = (.type2DArray, .astc_6x6_ldr, .shaderRead, .private)
        (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (VehicleModel.page, VehicleModel.page, layers, VehicleModel.levels)
        let t = gpu?.device.makeTexture(descriptor: d)
        t?.label = "Vehicles"
        return t
    }

    /// The table is made anew, not changed: a frame may still be reading the old one.
    private func write() {
        isStale = false
        guard !cars.isEmpty else { return }
        table = gpu?.device.makeBuffer(bytes: cars, length: cars.count * MemoryLayout<Car>.stride, options: .storageModeShared)
        table?.label = "Vehicles' cars"
    }

    /// Something is on its way, or its colours still come up: another frame has to follow.
    var isMoving: Bool { kinds.contains { $0.state == .copying || $0.born != nil } }

    /// Whether there is a model of this car, or will be: without one it stays a plain shape in its line's colour.
    func has(_ car: Int) -> Bool { table != nil && kindOf.indices.contains(car) && kinds[kindOf[car]].state != .broken }

    /// A car of this kind is in the picture.
    func want(_ kind: Int, _ now: Double, _ world: WorldContext) {
        let k = kinds[kind]
        k.seen = now
        guard k.state == .none, now - k.tried > world.gpu.arena.pause, kinds.count(where: { $0.state == .loading }) < 2 else { return }
        (k.state, k.tried) = (.loading, now)
        Task { [weak self, weak world, files, file = k.file] in
            let out = await Self.open(file, files)
            guard let self, let world else { return }
            guard let out else { k.state = .broken; world.feed.arrived(); return }
            arrived(k, out, world)
            world.feed.arrived()
        }
    }

    /// How wide what joins a coach to the next one is, and from which height to which; as much wider and higher as the coach is drawn.
    func join(_ c: Traffic.Coach) -> SIMD3<Float>? {
        guard let n = c.model, n < cars.count else { return nil }
        let m = cars[n], up = c.height / m.size.z
        return cars[n].page < 0 ? SIMD3(c.width * 0.55, 0.9, 3.0 * up) : SIMD3(m.join.x * c.width / m.size.y, m.join.y * up, m.join.z * up)
    }

    nonisolated private struct Opened: Sendable { var head: VehicleModel.Head, shapes: [UInt8], places: [[(corners: Int, numbers: Int, count: Int)]], pages: [[UInt8]] }

    @concurrent private nonisolated static func open(_ file: String, _ files: Files) async -> Opened? {
        guard let data = files(file), let m = try? VehicleModel(data) else { return nil }
        var out = Opened(head: m.head, shapes: [], places: [], pages: [])
        do {
            for (i, c) in m.head.cars.enumerated() {
                out.places.append(try c.lods.indices.map { l in
                    let raw = try m.level(i, l), at = out.shapes.count
                    out.shapes += raw
                    out.shapes += [UInt8](repeating: 0, count: (16 - out.shapes.count % 16) % 16)
                    return (at, at + c.lods[l].corners * MemoryLayout<VehicleCorner>.stride, c.lods[l].numbers)
                })
            }
            out.pages = try m.head.pages.indices.map(m.page)
        } catch { return nil }
        return out
    }

    private func arrived(_ k: Kind, _ o: Opened, _ world: WorldContext) {
        // (a list and a file that do not belong together: nothing of it is drawn)
        let at = o.head.cars.map { c in k.names.firstIndex(of: c.name).map { k.cars[$0] } }
        guard at.count == k.cars.count, !at.contains(nil), o.pages.count <= Self.most else { k.state = .broken; return }
        guard let slice = world.gpu.arena.take(o.shapes.count) else { k.state = .none; return }
        guard let pages = layers(o.pages.count, world) else { world.gpu.arena.give(slice, after: world.gpu.ring.frame); k.state = .none; return }
        o.shapes.withUnsafeBytes { slice.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        for (i, n) in at.enumerated() {
            let p = o.places[i], c = o.head.cars[i], f = c.faces
            guard let n, p.count == 2 else { continue }
            levels[n] = (Level(corners: p[0].corners, numbers: p[0].numbers, count: p[0].count), Level(corners: p[1].corners, numbers: p[1].numbers, count: p[1].count))
            func four(_ a: [Float]?) -> SIMD4<Float> { a.map { SIMD4($0[0], $0[1], $0[2], $0[3]) } ?? .zero }
            cars[n] = Car(side: four(f.side), left: four(f.left ?? f.side), front: four(f.front), rear: four(f.rear), roof: four(f.roof), size: SIMD4(c.length, c.width, c.height, c.floor),
                          join: SIMD4(c.join[0], c.join[1], c.join[2], c.lean))
        }
        (k.slice, k.pages, k.waiting, k.head, k.state) = (slice, pages, o.pages, o.head, .copying)
    }

    /// Free layers for the pages of one kind: more of them, or those of who has not been seen the longest.
    private func layers(_ n: Int, _ world: WorldContext) -> [Int]? {
        let done = world.gpu.ring.finished
        for l in leaving where l.frame <= done { taken[l.layer] = false }
        leaving.removeAll { $0.frame <= done }
        var free = taken.indices.filter { !taken[$0] }
        if free.count < n, taken.count < Self.most {
            grown = min(Self.most, max(Self.first, taken.count * 2, taken.count + n))
            taken += Array(repeating: false, count: grown - taken.count)
            free = taken.indices.filter { !taken[$0] }
        }
        guard free.count >= n else {
            let now = kinds.map(\.seen).max() ?? 0
            for k in kinds.filter({ $0.state == .there && now - $0.seen > Self.idle }).sorted(by: { $0.seen < $1.seen }).prefix(3) { leave(k, world) }
            return nil
        }
        let out = Array(free.prefix(n))
        for i in out { taken[i] = true }
        return out
    }
    /// The texture is to have so many layers.
    private var grown = first

    private func leave(_ k: Kind, _ world: WorldContext) {
        guard k.state == .there || k.state == .copying else { return }
        if let s = k.slice { world.gpu.arena.give(s, after: world.gpu.ring.frame) }
        leaving += k.pages.map { ($0, world.gpu.ring.frame) }
        for n in k.cars { cars[n].page = -1; levels[n] = nil }
        (k.slice, k.pages, k.waiting, k.made, k.head, k.born, k.state, isStale) = (nil, [], [], [], nil, nil, .none, true)
    }

    /// Copies one page of what has come: 0.6 MB are all a frame uploads.
    func before(_ commands: any MTLCommandBuffer, _ frame: WorldFrame, _ world: WorldContext) {
        // What a lost frame was to copy is not there: it is read once more.
        let gone = world.gpu.ring.lost(&told)
        if !gone.isEmpty { for k in kinds where gone.contains(moved) || k.made.contains(where: gone.contains) { leave(k, world) } }
        for k in kinds where k.born != nil && frame.time - k.born! > 0.4 {
            // (the shaders' clock begins anew every hour: from here on it does not matter)
            k.born = nil
            for n in k.cars { cars[n].born = -10 }
            isStale = true
        }
        defer { if isStale { write() } }
        guard let k = kinds.first(where: { $0.state == .copying }), let head = k.head, !k.waiting.isEmpty, let e = commands.makeBlitCommandEncoder() else { return }
        defer { e.endEncoding() }
        if grown > texture?.arrayLength ?? 0 {
            guard let t = make(grown) else { later(k, frame, world); return }
            if let old = texture { for l in 0..<old.mipmapLevelCount {
                let side = max(1, VehicleModel.page >> l)
                for i in 0..<old.arrayLength { e.copy(from: old, sourceSlice: i, sourceLevel: l, sourceOrigin: MTLOrigin(), sourceSize: MTLSize(width: side, height: side, depth: 1), to: t, destinationSlice: i, destinationLevel: l, destinationOrigin: MTLOrigin()) }
            } }
            (texture, moved) = (t, world.gpu.ring.frame)
        }
        let i = k.pages.count - k.waiting.count, bytes = k.waiting[0]
        guard let texture, let b = room(bytes.count, world) else { later(k, frame, world); return }
        k.waiting.removeFirst()
        k.made.append(world.gpu.ring.frame)
        bytes.withUnsafeBytes { b.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        var at = 0
        for (l, n) in head.pages[i].levels.enumerated() where l < texture.mipmapLevelCount {
            let side = VehicleModel.page >> l, row = (side + VehicleModel.block - 1) / VehicleModel.block * 16
            e.copy(from: b, sourceOffset: at, sourceBytesPerRow: row, sourceBytesPerImage: n, sourceSize: MTLSize(width: side, height: side, depth: 1), to: texture, destinationSlice: k.pages[i], destinationLevel: l, destinationOrigin: MTLOrigin())
            at += n
        }
        guard k.waiting.isEmpty else { return }
        let born = Float(frame.time.truncatingRemainder(dividingBy: 3600))
        for (i, c) in head.cars.enumerated() { if let q = k.names.firstIndex(of: c.name) { cars[k.cars[q]].page = Float(k.pages[head.cars[i].page]); cars[k.cars[q]].born = born } }
        (k.state, k.head, k.born, isStale) = (.there, nil, frame.time, true)
    }

    /// There is no memory for it now: it is tried again after a pause, and no frame is asked for until then.
    private func later(_ k: Kind, _ frame: WorldFrame, _ world: WorldContext) {
        leave(k, world)
        k.tried = frame.time
    }

    /// A buffer no frame reads any more.
    private func room(_ bytes: Int, _ world: WorldContext) -> (any MTLBuffer)? {
        let now = world.gpu.ring.frame, done = world.gpu.ring.finished
        if let i = staging.firstIndex(where: { $0.frame <= done && $0.buffer.length >= bytes }) { staging[i].frame = now; return staging[i].buffer }
        guard let b = world.gpu.device.makeBuffer(length: bytes, options: .storageModeShared) else { return nil }
        staging.append((b, now))
        return b
    }

    /// What has not been seen for a while goes; all of it when nobody sees the world.
    func makeRoom(_ world: WorldContext) {
        let now = kinds.map(\.seen).max() ?? 0
        for k in kinds where !world.isSeen || now - k.seen > Self.idle { leave(k, world) }
    }

    /// The same, and with it what is only there for the copying. (Frames on their way keep the buffers and the texture they read.)
    func shrink(_ world: WorldContext) {
        makeRoom(world)
        staging = []
        if !world.isSeen { (texture, taken, leaving, grown) = (nil, [], [], Self.first) }
    }
}
