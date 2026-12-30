import Metal
import simd

/// The models of the vehicles that are in the picture: read, unpacked and copied to the graphics chip in the background, and given back when nobody has seen them for a while.
/// Until one is there its cars are drawn as plain grey shapes.
final class TrafficModels {
    typealias Files = @Sendable (_ name: String) -> Data?

    /// A car as the shaders know it: `Car` there.
    struct Car: BitwiseCopyable {
        /// Where its faces are in the page: left, top, right, bottom; all 0: it has none of its own.
        var side = SIMD4<Float>(), left = SIMD4<Float>(), front = SIMD4<Float>(), rear = SIMD4<Float>(),
            roof = SIMD4<Float>()
        /// Length, width, height, and how high its floor is.
        var size = SIMD4<Float>()
        /// What joins it to the next: its width, from which height to which; and how far its front leans back.
        var join = SIMD4<Float>()
        /// What turns to stay level: how far before its middle each axle is.
        var turns = SIMD4<Float>()
        /// Its page, below 0: not there yet; and how high those axles are.
        var page: Float = -1, turnsAt: Float = 0, a: Float = 0, b: Float = 0
    }
    /// One level of a car in its kind's buffer.
    nonisolated struct Level: Sendable { var corners: Int, numbers: Int, count: Int }

    final class Kind {
        let file: String
        /// Its cars by their numbers in the fleet, in the file's order once that is read.
        var cars: [Int], names: [String]
        enum State { case none, loading, copying, there, broken }
        var state = State.none
        fileprivate(set) var slice: WorldArena.Slice?
        /// Its layers, `VehicleModel.layers` of them in each piece; and what is still being copied.
        fileprivate(set) var pages: [Int] = []
        fileprivate var coming: Opened?
        fileprivate(set) var seen = -Double.infinity
        /// When it was asked for last; endless: never again.
        fileprivate var tried = -Double.infinity
        /// It could not be read, and has not come since: its cars are plain shapes in their line's colour, also while it is tried again.
        fileprivate(set) var hasFailed = false
        /// It is being read; and when there was no room for it, how much it needs: it is not read again before there is.
        fileprivate var reading: Task<Void, Never>?
        fileprivate(set) var needs: (pages: Int, bytes: Int)?
        /// How often it was read.
        fileprivate(set) var reads = 0
        /// The frames that copied its pages.
        fileprivate(set) var made: [Int] = []
        /// Since when it comes in; nil: it is there.
        fileprivate var born: Double?
        init(file: String) {
            (self.file, cars, names) = (file, [], [])
        }
    }

    private let files: Files
    private(set) var kinds: [Kind] = []
    /// For each car of the fleet its kind, and its two levels once they are there.
    private(set) var kindOf: [Int] = [], levels: [(near: Level, middle: Level)?] = []
    private var cars: [Car] = []
    /// The cars as the shaders read them: a few buffers in turn, for a frame may still be reading the one before. `until`: the last frame that may.
    private var tables: [(buffer: any MTLBuffer, until: Int)] = [], current = 0
    var table: (any MTLBuffer)? { tables.isEmpty ? nil : tables[current].buffer }
    /// The pages, in pieces of a few layers each: one more is made in the background when it is needed, and goes when nothing is in it.
    private(set) var pieces: [(any MTLTexture)?] = Array(repeating: nil, count: VehicleModel.pieces)
    /// Stands in for those that are not there.
    private(set) var blank: (any MTLTexture)?
    private var isStale = false
    /// Which layers are taken, and those given back that a frame on its way may still read.
    private var taken = Array(repeating: false, count: VehicleModel.pieces * VehicleModel.layers), leaving: [(
        layer: Int,
        frame: Int
    )] = []
    /// How many lost frames it knows of (`WorldRing.lost`).
    private var told = 0
    /// The time of the last frame: what was seen then is in the picture.
    private var now = -Double.infinity

    /// Seconds after which what nobody sees goes when its room is wanted; and in which one that has come takes the plain shape's place.
    var idle = 6.0
    private static let comes = 0.25
    /// Seconds after which a file that could not be read is tried once more.
    var again = 30.0

    init(files: @escaping Files = TrafficModels.bundled) {
        self.files = files
    }

    nonisolated static let bundled: Files = { name in
        #if DEBUG
            if let r = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"] { return try? Data(
                contentsOf: URL(fileURLWithPath: r).deletingLastPathComponent().appending(path: "Vehicles/\(name).svm"),
                options: .alwaysMapped
            ) }
        #endif
        let url = Bundle.main.url(forResource: name, withExtension: "svm", subdirectory: "Vehicles") ?? Bundle.main.url(
            forResource: name,
            withExtension: "svm"
        )
        return url.flatMap { try? Data(contentsOf: $0, options: .alwaysMapped) }
    }

    /// The address of the folder the files are in, for the map, which reads their views from above.
    nonisolated static let folder: String? = {
        #if DEBUG
            if let r = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"] {
                return URL(fileURLWithPath: r).deletingLastPathComponent()
                    .appending(path: "Vehicles", directoryHint: .isDirectory).absoluteString
            }
        #endif
        let list = Bundle.main.url(forResource: "vehicles", withExtension: "json", subdirectory: "Vehicles")
            ?? Bundle.main.url(forResource: "vehicles", withExtension: "json")
        return list?.deletingLastPathComponent().absoluteString
    }()

    func build(_ gpu: WorldGPU, roster: VehicleRoster?) {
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
        guard !cars.isEmpty else { return }
        tables = (0 ..< 4).compactMap { _ in gpu.device.makeBuffer(
            bytes: cars,
            length: cars.count * MemoryLayout<Car>.stride,
            options: .storageModeShared
        ).map { ($0, 0) } }
        tables.forEach { $0.buffer.label = "Vehicles' cars" }
    }

    @concurrent private nonisolated static func piece(_ device: any MTLDevice) async -> sending (any MTLTexture)? {
        let d = MTLTextureDescriptor()
        (d.textureType, d.pixelFormat, d.usage, d.storageMode) = (.type2DArray, .astc_6x6_ldr, .shaderRead, .private)
        (d.width, d.height, d.arrayLength, d.mipmapLevelCount) = (
            VehicleModel.page,
            VehicleModel.page,
            VehicleModel.layers,
            VehicleModel.levels
        )
        let t = device.makeTexture(descriptor: d)
        t?.label = "Vehicles"
        return t
    }

    /// Into the next buffer no frame reads any more. (Is there none, the next frame does it.)
    private func write(_ ring: WorldRing) {
        guard let i = tables.indices.first(where: { $0 != current && tables[$0].until <= ring.finished })
        else { return }
        cars.withUnsafeBytes { tables[i].buffer.contents().copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        tables[current].until = ring.frame
        (current, isStale) = (i, false)
        for k in kinds where k.born == .infinity { k.born = now }
    }

    /// Something is on its way, or comes in: another frame has to follow.
    var isMoving: Bool { isStale || kinds.contains { $0.state == .copying || $0.born != nil } }

    /// Whether there is a model of this car, or will be: without one it stays a plain shape in its line's colour.
    func has(_ car: Int) -> Bool {
        !tables.isEmpty && kindOf.indices.contains(car) && !kinds[kindOf[car]].hasFailed
    }
    /// Whether some file could not be read: its cars have to be told to `want` all the same.
    var hasFailed: Bool { kinds.contains(where: \.hasFailed) }

    /// How much of a car's own shape is there, 0…1: it takes the plain one's place little by little.
    func share(_ car: Int) -> Float {
        levels[car] == nil ? 0 : kinds[kindOf[car]].born
            .map { Float(min(1, max(0, (now - $0) / Self.comes))) } ?? 1
    }

    /// At the start of each frame, also of one without vehicles. What a lost frame was to copy is not there: it is read once more.
    func begin(_ time: Double, _ world: WorldContext) {
        now = time
        let gone = world.gpu.ring.lost(&told)
        if !gone.isEmpty { for k in kinds where k.made.contains(where: gone.contains) { leave(k, world) } }
    }

    /// Cars of these kinds are in the picture. (All are marked before anybody asks for room: none of them makes any.)
    func want(_ isSeen: [Bool], _ world: WorldContext) {
        for (k, is_) in zip(kinds, isSeen) where is_ { k.seen = now }
        for (k, is_) in zip(kinds, isSeen)
            where is_ && (k.state == .none || k.state == .broken && now - k.tried > again)
        { read(
            k,
            world
        ) }
    }

    private func read(_ k: Kind, _ world: WorldContext) {
        // (it had no room, or was lost: again after a while, also when nothing moves)
        let left = k.tried + world.gpu.arena.pause - now
        guard left <= 0 else { world.soon(min(60, max(0.1, left))); return }
        guard kinds.count(where: { $0.state == .loading }) < 2, hasRoom(k, world) else { return }
        (k.state, k.tried) = (.loading, now)
        k.reads += 1
        let files: Files = files // (with its type: the compiler forgets that it may go to another thread)
        k.reading = Task { [weak self, weak world, file = k.file, device = world.gpu.device] in
            let out = await Self.open(file, files, device)
            // (nobody waits for it any more: `stop`)
            guard !Task.isCancelled, let self, let world else { return }
            if let out { await arrived(k, out, world) } else { fails(k) }
            guard !Task.isCancelled else { return }
            k.reading = nil
            world.feed.arrived()
        }
    }

    private func fails(_ k: Kind, forever: Bool = false) {
        (k.state, k.hasFailed) = (.broken, true)
        if forever { k.tried = .infinity }
    }

    /// Whether what found no room before has some now. If not, who has not been seen for a while goes, and a frame follows when its room is free, or when the next one may go;
    /// is all that there is in the picture, it stays a plain shape, and nothing is asked for.
    private func hasRoom(_ k: Kind, _ world: WorldContext) -> Bool {
        guard let needs = k.needs else { return true }
        let short = needs.pages - room(world)
        if short > 0 {
            let others = kinds.filter { $0.state == .there && $0.seen < now }.sorted { $0.seen < $1.seen }
            var goes = 0
            for o in others where now - o.seen > idle && goes < short { goes += o.pages.count; leave(o, world) }
            if goes > 0 { world.soon(0.05) } else if !leaving.isEmpty { world.soon(0.05) }
            else if let next = others.first { world.soon(max(
                0.05,
                idle - (now - next.seen)
            )) }
            return false
        }
        guard let slice = world.gpu.arena.take(needs.bytes)
        else { k.tried = now; world.soon(world.gpu.arena.pause); return false }
        world.gpu.arena.give(slice, after: 0)
        k.needs = nil
        return true
    }

    /// Nobody waits for it: its file is not read to its end, and it takes no room and asks for no frame.
    private func stop(_ k: Kind) {
        guard k.state == .loading else { return }
        k.reading?.cancel()
        (k.reading, k.state, k.tried) = (nil, .none, -.infinity)
    }

    /// How wide what joins a coach to the next one is, and from which height to which; as much wider and higher as the coach is drawn.
    func join(_ c: Traffic.Coach) -> SIMD3<Float>? {
        guard let n = c.model, n < cars.count else { return nil }
        let m = cars[n], up = c.height / m.size.z
        return cars[n].page < 0 ? SIMD3(c.width * 0.55, 0.9, 3.0 * up) : SIMD3(
            m.join.x * c.width / m.size.y,
            m.join.y * up,
            m.join.z * up
        )
    }

    /// A file, read: its pages lie in a buffer the graphics chip copies them from, one after the other.
    nonisolated fileprivate struct Opened { var head: VehicleModel.Head, shapes: [UInt8], places: [[Level]],
                                                pages: any MTLBuffer
    }

    @concurrent private nonisolated static func open(_ file: String, _ files: Files,
                                                     _ device: any MTLDevice) async -> sending Opened?
    {
        guard !Task.isCancelled, let data = files(file), let m = try? VehicleModel(data), let levels = try? m.levels(),
              let pages = device.makeBuffer(
                  length: max(1, m.head.pages.reduce(0) { $0 + VehicleModel.bytes($1) }),
                  options: .storageModeShared
              ) else { return nil }
        var shapes: [UInt8] = [], places: [[Level]] = [], at = 0
        for (c, raws) in zip(m.head.cars, levels) {
            places.append(zip(c.lods, raws).map { l, raw in
                let from = shapes.count
                shapes += raw
                shapes += [UInt8](repeating: 0, count: (16 - shapes.count % 16) % 16)
                return Level(
                    corners: from,
                    numbers: from + l.corners * MemoryLayout<VehicleCorner>.stride,
                    count: l.numbers
                )
            })
        }
        for i in m.head.pages.indices {
            guard !Task.isCancelled, let raw = try? m.page(i) else { return nil }
            raw.withUnsafeBytes { (pages.contents() + at).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
            at += raw.count
        }
        return Opened(head: m.head, shapes: shapes, places: places, pages: pages)
    }

    private func arrived(_ k: Kind, _ o: Opened, _ world: WorldContext) async {
        // (a list and a file that do not belong together: nothing of it is drawn)
        guard Set(o.head.cars.map(\.name)) == Set(k.names), o.head.cars.count == k.cars.count,
              o.head.pages.count <= taken.count
        else { fails(
            k,
            forever: true
        ); return }
        // (made while nobody waits; the other file that comes may need one, too)
        var isShort = false
        while free(world).count < o.head.pages.count, pieces.contains(where: { $0 == nil }) {
            guard let t = await Self.piece(world.gpu.device), !Task.isCancelled else { isShort = true; break }
            if let i = pieces.firstIndex(where: { $0 == nil }) { pieces[i] = t }
        }
        guard !Task.isCancelled else { return }
        let layers = free(world).prefix(o.head.pages.count)
        guard layers.count == o.head.pages.count, let slice = world.gpu.arena.take(o.shapes.count) else {
            // (no room: `hasRoom` sees to it, in the next frame that shows one; has the system none for a piece, nobody can say when: after a while, as with a file that cannot be read)
            if isShort { fails(k) } else { (k.needs, k.state, k.tried) = (
                (o.head.pages.count, o.shapes.count),
                .none,
                -.infinity
            ) }
            return
        }
        o.shapes.withUnsafeBytes { slice.contents.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        for i in layers { taken[i] = true }
        (k.slice, k.pages, k.coming, k.state) = (slice, Array(layers), o, .copying)
    }

    /// The layers nothing is in, of the pieces there are.
    private func free(_ world: WorldContext) -> [Int] {
        let done = world.gpu.ring.finished
        for l in leaving where l.frame <= done { taken[l.layer] = false }
        leaving.removeAll { $0.frame <= done }
        return taken.indices.filter { !taken[$0] && pieces[$0 / VehicleModel.layers] != nil }
    }

    /// How many pages would find a place, also in pieces that are not made yet.
    private func room(_ world: WorldContext) -> Int {
        free(world).count + pieces.count { $0 == nil } * VehicleModel
            .layers
    }

    private func leave(_ k: Kind, _ world: WorldContext) {
        guard k.state == .there || k.state == .copying else { return }
        if let s = k.slice { world.gpu.arena.give(s, after: world.gpu.ring.frame) }
        leaving += k.pages.map { ($0, world.gpu.ring.frame) }
        for n in k.cars { cars[n].page = -1; levels[n] = nil }
        (k.slice, k.pages, k.coming, k.made, k.born, k.state, isStale) = (nil, [], nil, [], nil, .none, true)
    }

    /// Copies one page of what has come: 0.6 MB are all a frame uploads.
    func before(_ commands: any MTLCommandBuffer, _ world: WorldContext) {
        for k in kinds where k.born != nil && now - k.born! > Self.comes + 0.1 {
            k.born = nil
        }
        defer { if isStale { write(world.gpu.ring) } }
        guard let k = kinds.first(where: { $0.state == .copying }), let o = k.coming,
              let slice = k.slice else { return }
        if k.made.count < k.pages.count {
            let layer = k.pages[k.made.count]
            guard let piece = pieces[layer / VehicleModel.layers],
                  let e = commands.makeBlitCommandEncoder() else { return }
            var at = o.head.pages[..<k.made.count].reduce(0) { $0 + VehicleModel.bytes($1) }
            for (l, n) in o.head.pages[k.made.count].levels.enumerated() {
                let side = VehicleModel.page >> l, row = (side + VehicleModel.block - 1) / VehicleModel.block * 16
                e.copy(
                    from: o.pages,
                    sourceOffset: at,
                    sourceBytesPerRow: row,
                    sourceBytesPerImage: n,
                    sourceSize: MTLSize(width: side, height: side, depth: 1),
                    to: piece,
                    destinationSlice: layer % VehicleModel.layers,
                    destinationLevel: l,
                    destinationOrigin: MTLOrigin()
                )
                at += n
            }
            e.endEncoding()
            k.made.append(world.gpu.ring.frame)
        }
        guard k.made.count == k.pages.count else { return }
        for (c, p) in zip(o.head.cars, o.places) {
            guard let q = k.names.firstIndex(of: c.name) else { continue }
            func four(_ a: [Float]?) -> SIMD4<Float> {
                a.map { SIMD4($0[0], $0[1], $0[2], $0[3]) } ?? .zero
            }
            let f = c.faces, n = k.cars[q]
            func inBuffer(_ l: Level) -> Level {
                Level(
                    corners: slice.offset + l.corners,
                    numbers: slice.offset + l.numbers,
                    count: l.count
                )
            }
            levels[n] = (inBuffer(p[0]), inBuffer(p[1]))
            cars[n] = Car(
                side: four(f.side),
                left: four(f.left ?? f.side),
                front: four(f.front),
                rear: four(f.rear),
                roof: four(f.roof),
                size: SIMD4(c.length, c.width, c.height, c.floor),
                join: SIMD4(c.join[0], c.join[1], c.join[2], c.lean),
                turns: SIMD4(c.turns.map { $0.x + Array(repeating: 0, count: 4 - $0.x.count) } ?? [0, 0, 0, 0]),
                page: Float(k.pages[c.page]),
                turnsAt: c.turns?.z ?? 0
            )
        }
        (k.state, k.coming, k.born, k.hasFailed, isStale) = (.there, nil, .infinity, false, true)
        // (it comes in from the frame on in which the shaders know its page: `write`)
    }

    /// Another part needs memory: what has not been seen for a while goes.
    func makeRoom(_ world: WorldContext) {
        for k in kinds where now - k.seen > idle { leave(k, world) }
    }

    /// The system does, or the map rests: all goes that was not in the last picture, and with it the pieces nothing is left in. (Frames on their way keep those they read.)
    func shrink(_ world: WorldContext) {
        for k in kinds where !world.isSeen || k.seen < now { stop(k); leave(k, world); k.needs = nil }
        for (p, piece) in pieces.enumerated() where piece != nil {
            let own = p * VehicleModel.layers ..< (p + 1) * VehicleModel.layers, going = Set(leaving.map(\.layer))
            guard own.allSatisfy({ !taken[$0] || going.contains($0) }) else { continue }
            pieces[p] = nil
            for i in own { taken[i] = false }
            leaving.removeAll { own.contains($0.layer) }
        }
        // (one that could not be read may be the next time)
        if !world.isSeen { for k in kinds where k.state == .broken && k.tried < .infinity { k.tried = -.infinity } }
    }
}
