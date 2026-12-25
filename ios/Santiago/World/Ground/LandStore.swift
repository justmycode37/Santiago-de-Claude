import CoreLocation
import Foundation
import Metal
import os

/// The tiles of the land on the graphics chip, in parts of the world's big buffers.
final class LandStore {
    /// Where a tile's vertices and triangles are.
    struct Place { var slice: WorldArena.Slice, triangles: Int, short: Bool, bytes: Int }
    /// The frame each place was last of use, by the place. (Not in the slots: to change one of a dictionary's values takes memory.)
    private var uses: [Int] = []

    /// Bytes of land at most: what the graphics chip reads, and what a tile keeps besides to say how high it is.
    var limit = 96 << 20
    private(set) var bytes = 0
    private(set) var places: [Place?] = []
    var slots: [TileKey: LandSlot] = [:]
    private(set) var empty: Set<TileKey> = []
    /// Grows with every tile that comes: what stands on the land looks again.
    private(set) var version = 0
    /// Recent `(version, rect)` land changes (arrivals and evictions) so callers (e.g. `BridgePart`) can skip unrelated distant land updates without scanning.
    private var changes: [(version: Int, rect: MercatorRect)] = []
    /// Minimum `since` version for which `changes` is complete; raised when entries drop off the 64-entry ring or on `clear`.
    private var changeFloor = 0
    private static let maxChanges = 64
    private var busy: Set<TileKey> = []
    /// Tiles that came before the one above them; pauses prediction at `maxEarly` and resumes at `resumeEarly` to avoid oscillation.
    private var early: [TileKey: TileBlob] = [:] {
        didSet {
            if early.count >= Self.maxEarly { earlyPaused = true }
            else if early.count <= Self.resumeEarly { earlyPaused = false }
        }
    }
    private var earlyPaused = false
    /// Sheets already opened off the main thread while waiting for their parent.
    private var earlySheets: [TileKey: (sheet: LandSheet, own: Int)] = [:]
    /// Pre-baked GPU-layout land tiles on disk (mapped, directly copied to GPU buffers on warm visits).
    private var gpuShelf: TileShelf?
    /// When there last was no room for a tile.
    private(set) var full = -Double.infinity
    /// Incremented on `clear(_:)` so in-flight disk/GPU loads from before a clear never land afterward.
    private var generation = 0
    /// Monotonic identity for each published `LandSlot` so retained overview tiles (z6–z9) still receive their off-main `LandSheet` across `clear(_:)`.
    private var nextSerial: UInt64 = 0
    /// Warm-start slots whose off-main height `LandSheet` is still being opened, keyed by slot serial and precomputed tile rect.
    private var pendingSheets: [TileKey: (serial: UInt64, rect: MercatorRect)] = [:]
    /// For tests: pauses warm off-main `LandSheet` attachment right before applying it to the slot.
    var beforeWarmSheetAttach: (() async -> Void)?

    private func takeSerial() -> UInt64 {
        nextSerial &+= 1
        return nextSerial
    }

    /// Deterministic FNV-1a cache version hashing terrain day/version, mesh format, app build, and every landmark cut polygon so any change invalidates stale GPU-layout tiles.
    nonisolated static func cacheVersion(day: Int, version: String, meshVersion: Int, build: String, cuts: [LandCut]) -> Int {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func mix(_ v: UInt64) { h ^= v; h &*= 0x0000_0100_0000_01b3 }
        @inline(__always) func mixString(_ s: String) { for b in s.utf8 { mix(UInt64(b)) }; mix(0xff) }
        mix(UInt64(bitPattern: Int64(day)))
        mixString(version)
        mix(UInt64(bitPattern: Int64(meshVersion)))
        mixString(build)
        mix(UInt64(cuts.count))
        for c in cuts {
            mix(c.most.map { $0.bitPattern } ?? 0x1111_1111_1111_1111)
            mix(c.least.map { $0.bitPattern } ?? 0x2222_2222_2222_2222)
            for p in c.inner { mix(p.x.bitPattern); mix(p.y.bitPattern) }
            for p in c.outer { mix(p.x.bitPattern); mix(p.y.bitPattern) }
        }
        let folded = Int((h ^ (h >> 32)) & 0x7fff_ffff)
        return folded == 0 ? 1 : folded
    }

    private nonisolated static var appBuild: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "")-\(info?["CFBundleVersion"] as? String ?? "")"
    }

    private nonisolated static let versionCache = OSAllocatedUnfairLock<Int?>(initialState: nil)

    /// Computes and caches the `land-gpu` version (including `landmarks.json` cuts) off the main thread once per app start.
    @concurrent nonisolated static func resolvedGPUVersion() async -> Int {
        if let cached = versionCache.withLock({ $0 }) { return cached }
        let v = cacheVersion(day: DatedSet.land.start.day, version: DatedSet.land.start.version, meshVersion: LandMesh.version, build: appBuild, cuts: cuts)
        return versionCache.withLock { existing in
            if let existing { return existing }
            existing = v
            return v
        }
    }

    private nonisolated static var gpuVersion: Int {
        if let cached = versionCache.withLock({ $0 }) { return cached }
        let v = cacheVersion(day: DatedSet.land.start.day, version: DatedSet.land.start.version, meshVersion: LandMesh.version, build: appBuild, cuts: cuts)
        return versionCache.withLock { existing in
            if let existing { return existing }
            existing = v
            return v
        }
    }

    /// Enables the companion pre-baked GPU-layout disk cache in `folder` (120 MB; combined with `LandSource` 130 MB = 250 MB budget).
    /// Pass `version` precomputed off the main thread via `resolvedGPUVersion()` so `prepare()` never reads `landmarks.json`.
    func configureCache(folder: URL, version: Int? = nil) {
        guard gpuShelf == nil else { return }
        gpuShelf = TileShelf(folder: folder, name: "land-gpu", version: version ?? Self.gpuVersion, limit: 120_000_000)
    }

    func used(_ places: [Int], _ frame: Int) { for p in places { uses[p] = frame } }
    func nothing(at k: TileKey) {
        empty.insert(k)
        dropEarly(under: k)
    }
    func isComing(_ k: TileKey) -> Bool { busy.contains(k) || early[k] != nil || earlySheets[k] != nil }
    /// Maximum number of tiles buffered waiting for a missing parent, and the lower threshold where prediction resumes.
    static let maxEarly = 32, resumeEarly = 16
    /// True once `early` hits `maxEarly` until it drains to `resumeEarly`, stopping prediction churn without oscillating at 32.
    var isEarlyFull: Bool { earlyPaused }
    /// Count of buffered tiles awaiting a parent, exposed for tests.
    var earlyCount: Int { early.count + earlySheets.count }

    /// Some are being copied.
    var isBusy: Bool { !busy.isEmpty }

    /// Drops buffered children that are no longer wanted (neither the tile nor any missing ancestor is still wished),
    /// so jumping away immediately frees `early` while a stalled parent at the current place does not churn.
    func pruneEarly(keeping wanted: Set<TileKey>) {
        guard !early.isEmpty || !earlySheets.isEmpty else { return }
        func isRelevant(_ k: TileKey) -> Bool {
            if wanted.contains(k) { return true }
            var p = k
            while p.level > LandTree.first {
                p = LandGrid.parent(p)
                if wanted.contains(p) { return true }
            }
            return false
        }
        for k in Array(early.keys) where !isRelevant(k) { early[k] = nil; earlySheets[k] = nil }
        for k in Array(earlySheets.keys) where early[k] == nil { earlySheets[k] = nil }
    }

    private func dropEarly(under ancestor: TileKey) {
        for k in Array(early.keys) where k == ancestor || (k.level > ancestor.level && LandGrid.parent(k, up: Int(k.level - ancestor.level)) == ancestor) {
            early[k] = nil
            earlySheets[k] = nil
        }
        for k in Array(earlySheets.keys) where k == ancestor || (k.level > ancestor.level && LandGrid.parent(k, up: Int(k.level - ancestor.level)) == ancestor) {
            earlySheets[k] = nil
        }
    }

    private func recordChange(version v: Int, rect: MercatorRect) {
        if changes.count >= Self.maxChanges {
            let overflow = changes.count - Self.maxChanges + 1
            let droppedVersion = changes[overflow - 1].version
            changes.removeFirst(overflow)
            changeFloor = max(changeFloor, droppedVersion)
        }
        changes.append((v, rect))
    }

    private func bumpVersion(in rect: MercatorRect) {
        version += 1
        recordChange(version: version, rect: rect)
    }

    /// Whether any land arrival or eviction strictly after `since` overlapped `rect` (conservatively `true` before first look, across `clear`, or when older entries fell off the 64-entry ring).
    func changed(since: Int, in rect: MercatorRect) -> Bool {
        if since >= version { return false }
        guard since >= changeFloor else { return true }
        for c in changes where c.version > since {
            if c.rect.meets(rect) { return true }
        }
        return false
    }

    /// Copies a tile over, away from the main thread; nothing draws from it before that is done.
    /// Every tile published into `slots` requires its parent in `slots` so `height(at:)`/`off(at:)` never expose undrawn land.
    /// On warm visits the GPU-layout mesh is mapped from disk and copied straight to the GPU once its parent is present.
    func put(_ key: TileKey, _ blob: TileBlob, _ gpu: WorldGPU, now: @escaping () -> Double, done: @escaping () -> Void) {
        guard slots[key] == nil, !busy.contains(key) else { return }
        guard key.level == LandTree.first || slots[LandGrid.parent(key)] != nil else {
            bufferEarly(key, blob)
            return
        }

        if let shelf = gpuShelf, shelf.isOnDisk(key) != false {
            let preopened = earlySheets.removeValue(forKey: key)
            let gen = generation
            busy.insert(key)
            Task {
                if case let .tile(baked) = await Self.readBaked(shelf, key) {
                    if let meta = await Self.validateBaked(baked) {
                        defer { busy.remove(key) }
                        guard self.generation == gen, slots[key] == nil, key.level == LandTree.first || slots[LandGrid.parent(key)] != nil else { return }
                        let verticesBytes = meta.points * MemoryLayout<LandVertex>.stride
                        let indexBytes = meta.corners * (meta.short ? 2 : 4)
                        let size = verticesBytes + indexBytes
                        let extraOwn = preopened?.own ?? 0
                        drop(to: limit - size - extraOwn, gpu)
                        guard let slice = gpu.arena.take(size) else { full = now(); done(); return }
                        // Start opening the height-query LandSheet in parallel with copying baked GPU bytes unless already pre-opened in `earlySheets`.
                        let sheetTask: Task<(sheet: LandSheet, own: Int)?, Never>? = preopened == nil
                            ? Task.detached(priority: .userInitiated) { await Self.open(key, blob) }
                            : nil
                        let to = Memory(vertices: slice.contents.bindMemory(to: LandVertex.self, capacity: meta.points), triangles: slice.contents + verticesBytes)
                        await Self.copyBaked(baked, to, verticesBytes: verticesBytes, indexBytes: indexBytes)
                        guard self.generation == gen, slots[key] == nil, key.level == LandTree.first || slots[LandGrid.parent(key)] != nil else {
                            sheetTask?.cancel()
                            gpu.arena.give(slice, after: gpu.ring.frame)
                            return
                        }
                        bytes += slice.bytes + extraOwn
                        let born = max(now(), (slots[LandGrid.parent(key)]?.born ?? 0) + LandTree.fade * 0.5)
                        let place = places.firstIndex { $0 == nil } ?? places.count
                        if place == places.count { places.append(nil); uses.append(0) }
                        places[place] = Place(slice: slice, triangles: verticesBytes, short: meta.short, bytes: slice.bytes + extraOwn)
                        uses[place] = gpu.ring.frame
                        let serial = takeSerial()
                        var slot = LandSlot(key: key, low: meta.low, range: meta.range, parts: meta.parts, steps: meta.steps, place: place, born: key.level == LandTree.first ? 0 : born, serial: serial)
                        if let preopened { slot.sheet = preopened.sheet }
                        slots[key] = slot
                        bumpVersion(in: slot.rect)
                        cascadeChildren(of: key, gpu: gpu, now: now, done: done)
                        done()
                        if let sheetTask {
                            pendingSheets[key] = (serial, slot.rect)
                            Task { [weak self] in
                                let opened = await sheetTask.value
                                if let hook = self?.beforeWarmSheetAttach { await hook() }
                                guard let self else { return }
                                if self.pendingSheets[key]?.serial == serial { self.pendingSheets[key] = nil }
                                guard var slot = self.slots[key], slot.serial == serial else { return }
                                if let (sheet, own) = opened {
                                    slot.sheet = sheet
                                    self.slots[key] = slot
                                    self.bytes += own
                                    if var p = self.places[slot.place] { p.bytes += own; self.places[slot.place] = p }
                                    self.drop(to: self.limit, gpu)
                                    self.bumpVersion(in: slot.rect)
                                    self.cascadeChildren(of: key, gpu: gpu, now: now, done: done)
                                    done()
                                } else {
                                    await Self.removeBaked(shelf, key)
                                    guard let current = self.slots[key], current.serial == serial else { return }
                                    self.evictSubtree(key, gpu)
                                    self.nothing(at: key)
                                    self.bumpVersion(in: current.rect)
                                    done()
                                }
                            }
                        }
                        return
                    }
                    await Self.removeBaked(shelf, key)
                }
                busy.remove(key)
                guard self.generation == gen else { return }
                if let preopened, earlySheets[key] == nil { earlySheets[key] = preopened }
                putStandard(key, blob, gpu, now: now, done: done)
            }
            return
        }

        putStandard(key, blob, gpu, now: now, done: done)
    }

    private func bufferEarly(_ key: TileKey, _ blob: TileBlob) {
        if early[key] == nil, early.count >= Self.maxEarly {
            guard let deepest = early.keys.max(by: { $0.level < $1.level }), key.level < deepest.level else { return }
            early[deepest] = nil
            earlySheets[deepest] = nil
        }
        early[key] = blob
        if earlySheets[key] == nil {
            let gen = generation
            Task { [weak self] in
                guard let opened = await Self.open(key, blob) else { return }
                guard let self, self.generation == gen, self.slots[key] == nil, self.early[key] != nil else { return }
                self.earlySheets[key] = opened
            }
        }
    }

    private func evictSubtree(_ key: TileKey, _ gpu: WorldGPU) {
        for q in 0..<4 {
            let child = LandGrid.child(key, q)
            if slots[child] != nil { evictSubtree(child, gpu) }
        }
        guard let current = slots.removeValue(forKey: key) else { return }
        pendingSheets[key] = nil
        if let p = places[current.place] {
            gpu.arena.give(p.slice, after: gpu.ring.frame)
            bytes -= p.bytes
            places[current.place] = nil
        }
    }

    private func putStandard(_ key: TileKey, _ blob: TileBlob, _ gpu: WorldGPU, now: @escaping () -> Double, done: @escaping () -> Void) {
        guard slots[key] == nil, !busy.contains(key) else { return }
        let aboveSlot = slots[LandGrid.parent(key)]
        guard key.level == LandTree.first || aboveSlot?.sheet != nil else {
            bufferEarly(key, blob)
            return
        }
        let preopened = earlySheets.removeValue(forKey: key)
        let gen = generation
        busy.insert(key)
        let shelf = gpuShelf
        Task {
            defer { busy.remove(key) }
            let opened: (sheet: LandSheet, own: Int)?
            if let preopened { opened = preopened } else { opened = await Self.open(key, blob) }
            guard self.generation == gen else { return }
            guard let (sheet, own) = opened else {
                // (it is damaged: until the app starts again the coarser one stands for it)
                nothing(at: key)
                done()
                return
            }
            let vertices = sheet.points * MemoryLayout<LandVertex>.stride, size = vertices + sheet.corners * (sheet.short ? 2 : 4)
            drop(to: limit - size - own, gpu)
            guard let slice = gpu.arena.take(size) else { full = now(); done(); return }
            let to = Memory(vertices: slice.contents.bindMemory(to: LandVertex.self, capacity: sheet.points), triangles: slice.contents + vertices)
            let steps = await Self.copy(sheet, aboveSlot, to, shelf: shelf, key: key)
            // (the one above it is gone meanwhile: without it nothing leads to this one)
            guard self.generation == gen, key.level == LandTree.first || slots[LandGrid.parent(key)] != nil else { gpu.arena.give(slice, after: gpu.ring.frame); done(); return }
            bytes += slice.bytes + own
            // (one after the other: a tile waits until the one above it has come in, so there are never two steps at once)
            let born = max(now(), (slots[LandGrid.parent(key)]?.born ?? 0) + LandTree.fade * 0.5)
            let place = places.firstIndex { $0 == nil } ?? places.count
            if place == places.count { places.append(nil); uses.append(0) }
            places[place] = Place(slice: slice, triangles: vertices, short: sheet.short, bytes: slice.bytes + own)
            uses[place] = gpu.ring.frame
            slots[key] = LandSlot(sheet, steps: steps, place: place, born: key.level == LandTree.first ? 0 : born, serial: takeSerial())
            bumpVersion(in: sheet.rect)
            cascadeChildren(of: key, gpu: gpu, now: now, done: done)
            done()
        }
    }

    private func cascadeChildren(of key: TileKey, gpu: WorldGPU, now: @escaping () -> Double, done: @escaping () -> Void) {
        for q in 0..<4 {
            let c = LandGrid.child(key, q)
            if let b = early.removeValue(forKey: c) { put(c, b, gpu, now: now, done: done) }
        }
    }

    private nonisolated struct Memory: @unchecked Sendable { let vertices: UnsafeMutablePointer<LandVertex>, triangles: UnsafeMutableRawPointer }
    private nonisolated struct BakedMeta: Sendable {
        let low: Float, range: Float, points: Int, corners: Int, short: Bool
        let steps: LandSheet.Steps, parts: [LandMesh.Part]
    }
    /// Where the landmarks in the app want the land lower or higher. (Made once, by the first tile, away from the main thread.)
    private nonisolated static let cuts = LandmarkPart.app?.cuts ?? []
    /// - Returns: the tile, and the bytes it keeps in memory: its file is mapped from the disk, unless a landmark has changed it.
    @concurrent private nonisolated static func open(_ key: TileKey, _ blob: TileBlob) async -> (sheet: LandSheet, own: Int)? {
        let new = LandCut.apply(cuts, to: blob, key), isSame = blob.data.withUnsafeBytes { a in new.data.withUnsafeBytes { a.baseAddress == $0.baseAddress } }
        return LandSheet(key, new).map { ($0, $0.bytes + (isSame ? 0 : new.bytes)) }
    }
    @concurrent private nonisolated static func readBaked(_ shelf: TileShelf, _ key: TileKey) async -> TileShelf.Kept? { shelf.read(key, isMapped: true) }
    @concurrent private nonisolated static func removeBaked(_ shelf: TileShelf, _ key: TileKey) async { shelf.remove(key) }
    @concurrent private nonisolated static func validateBaked(_ blob: TileBlob) async -> BakedMeta? { parseBaked(blob) }

    private nonisolated static func parseBaked(_ blob: TileBlob) -> BakedMeta? {
        let head = blob.array(0, as: Float.self), parts = blob.array(1, as: LandMesh.Part.self)
        guard head.count == 7, parts.count == 17, head.allSatisfy(\.isFinite) else { return nil }
        guard head[1] > 0, (3...1e7).contains(head[2]), (3...1e8).contains(head[3]),
              head[4] >= 0, head[5] >= 0, head[6] >= 0 else { return nil }
        let points = Int(head[2]), corners = Int(head[3]), short = points <= LandMesh.narrow
        guard points > 2, corners >= 3,
              blob.size(2) == points * MemoryLayout<LandVertex>.stride,
              blob.size(3) == corners * (short ? 2 : 4),
              Int(parts[16].first) <= corners,
              parts.allSatisfy({
                  Int($0.first) + Int($0.count) <= corners &&
                  $0.west.isFinite && $0.east.isFinite && $0.north.isFinite && $0.south.isFinite &&
                  ($0.count == 0 || ($0.low.isFinite && $0.high.isFinite))
              }) else { return nil }
        var valid = true
        if short {
            blob.read(3, as: UInt16.self) { idx in
                for i in 0..<corners where Int(idx[i]) >= points { valid = false; return }
            }
        } else {
            blob.read(3, as: UInt32.self) { idx in
                for i in 0..<corners where Int(idx[i]) >= points { valid = false; return }
            }
        }
        guard valid else { return nil }
        return BakedMeta(low: head[0], range: head[1], points: points, corners: corners, short: short,
                         steps: LandSheet.Steps(usual: head[4], most: head[5], edge: head[6]), parts: parts)
    }

    @concurrent private nonisolated static func copyBaked(_ blob: TileBlob, _ to: Memory, verticesBytes: Int, indexBytes: Int) async {
        blob.read(2, as: UInt8.self) { if let p = $0.baseAddress { UnsafeMutableRawPointer(to.vertices).copyMemory(from: p, byteCount: verticesBytes) } }
        blob.read(3, as: UInt8.self) { if let p = $0.baseAddress { to.triangles.copyMemory(from: p, byteCount: indexBytes) } }
    }

    @concurrent private nonisolated static func copy(_ sheet: LandSheet, _ aboveSlot: LandSlot?, _ to: Memory, shelf: TileShelf?, key: TileKey) async -> LandSheet.Steps {
        sheet.blob.read(3, as: UInt8.self) { to.triangles.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let steps = sheet.write(to: to.vertices, above: aboveSlot?.sheet)
        if let shelf {
            var w = TileBlob.Writer()
            w.add([sheet.low, sheet.range, Float(sheet.points), Float(sheet.corners), steps.usual, steps.most, steps.edge])
            w.add(sheet.parts)
            w.add(Array(UnsafeBufferPointer(start: to.vertices, count: sheet.points)))
            sheet.blob.read(3, as: UInt8.self) { w.add(Array($0)) }
            if let baked = try? w.blob() { shelf.writeAsync(key, baked) }
        }
        return steps
    }

    /// Gives back the tiles that were of no use for longest, down to so many bytes: never one of the last frames, never one with a child that is there.
    /// - Parameter all: also the last frames', but for the overview in the app
    private func drop(to size: Int, _ gpu: WorldGPU, all: Bool = false) {
        let earlyBytes = earlySheets.values.reduce(0) { $0 + $1.own }
        if bytes + earlyBytes > size, !earlySheets.isEmpty { earlySheets = [:] }
        guard bytes > size else { return }
        let last = all ? Int.max : gpu.ring.frame - 8, first = all ? LandSource.inside : LandTree.first
        // (one is of use whenever its children are, so they come before it)
        let old = slots.filter { $0.key.level > first && uses[$0.value.place] < last }.sorted { (uses[$0.value.place], -$0.key.level) < (uses[$1.value.place], -$1.key.level) }
        for (key, slot) in old where bytes > size && !(0..<4).contains(where: { slots[LandGrid.child(key, $0)] != nil }) {
            slots[key] = nil
            pendingSheets[key] = nil
            recordChange(version: version + 1, rect: slot.rect)
            guard let place = places[slot.place] else { continue }
            gpu.arena.give(place.slice, after: gpu.ring.frame)
            bytes -= place.bytes
            places[slot.place] = nil
        }
    }

    /// Nobody sees the land.
    func clear(_ gpu: WorldGPU) {
        generation += 1
        early = [:]
        earlySheets = [:]
        drop(to: 0, gpu, all: true)
        changes.removeAll(keepingCapacity: true)
        changeFloor = version + 1
    }

    /// Down to so many bytes, what is on the screen stays.
    func shrink(to size: Int, _ gpu: WorldGPU) {
        early = [:]
        earlySheets = [:]
        drop(to: size, gpu)
    }

    /// So many bytes less, as far as they are not on the screen.
    func makeRoom(_ size: Int, _ gpu: WorldGPU) { drop(to: bytes - size, gpu) }

    /// Metres above the sea on the finest mesh there is; nil where there is no land (yet).
    func height(at p: CLLocationCoordinate2D) -> Double? { Self.height(at: p, slots) }
    nonisolated static func height(at p: CLLocationCoordinate2D, _ slots: [TileKey: LandSlot]) -> Double? {
        var k = LandGrid.key(LandTree.last, p)
        while k.level >= LandTree.first {
            if let s = slots[k]?.sheet { return s.spot(mercator: LocalFrame.x(p.longitude), LocalFrame.y(p.latitude)).map { Double($0.height) } }
            k = LandGrid.parent(k)
        }
        return nil
    }

    /// Conservative terrain elevation bounds `(low, high)` in metres above sea level over a degree rectangle,
    /// using the finest loaded `LandSlot` without heap allocations. Flat tiles resolve in O(1) from `parts`;
    /// coarse or steep tiles sample midpoint + 4 corners and add mesh approximation and intra-cell relief margins.
    func heightRange(west: Double, south: Double, east: Double, north: Double) -> (low: Double, high: Double)? {
        Self.heightRange(west: west, south: south, east: east, north: north, slots)
    }

    nonisolated static func heightRange(west: Double, south: Double, east: Double, north: Double, _ slots: [TileKey: LandSlot]) -> (low: Double, high: Double)? {
        guard !slots.isEmpty else { return nil }
        let midLon = (west + east) * 0.5, midLat = (south + north) * 0.5
        let mWest = LocalFrame.x(west), mEast = LocalFrame.x(east)
        let mNorth = LocalFrame.y(north), mSouth = LocalFrame.y(south)

        func slotPartRange(_ s: LandSlot, _ xWest: Double, _ xEast: Double, _ yNorth: Double, _ ySouth: Double) -> (low: Double, high: Double, span: Double) {
            let invW = Double(LandMesh.full) / s.rect.width, invH = Double(LandMesh.full) / s.rect.height
            let x0 = Float(max(0, min(Double(LandMesh.full), (xWest - s.rect.west) * invW)))
            let x1 = Float(max(0, min(Double(LandMesh.full), (xEast - s.rect.west) * invW)))
            let y0 = Float(max(0, min(Double(LandMesh.full), (yNorth - s.rect.north) * invH)))
            let y1 = Float(max(0, min(Double(LandMesh.full), (ySouth - s.rect.north) * invH)))
            var lo = Float.infinity, hi = -Float.infinity
            for i in 0..<min(16, s.parts.count) {
                let p = s.parts[i]
                if p.count > 0, p.east >= x0, p.west <= x1, p.south >= y0, p.north <= y1 {
                    if p.low < lo { lo = p.low }
                    if p.high > hi { hi = p.high }
                }
            }
            if lo > hi { (lo, hi) = (s.low, s.low + s.range) }
            let err = LandGrid.nominal(Int(s.key.level))
            return (Double(lo) - err, Double(hi) + err, Double(hi - lo))
        }

        // Locate the finest loaded slot covering the midpoint (preferring one with a ready LandSheet,
        // while keeping the finest baked slot whose `parts` may already tighten warm starts).
        var k = LandGrid.key(LandTree.last, CLLocationCoordinate2D(latitude: midLat, longitude: midLon))
        var bestSlot: LandSlot?, sheetSlot: LandSlot?
        while k.level >= LandTree.first {
            if let s = slots[k] {
                if bestSlot == nil { bestSlot = s }
                if s.sheet != nil { sheetSlot = s; break }
            }
            k = LandGrid.parent(k)
        }
        guard let finest = bestSlot else { return nil }

        // Fast path: if the finest loaded slot fully contains the rectangle and its overlapping 1/16th parts
        // have small vertical relief (<= 40 m), `parts` already give exact triangle min/max with zero `spot` lookups.
        let finestContains = mWest >= finest.rect.west && mEast <= finest.rect.east && mNorth >= finest.rect.north && mSouth <= finest.rect.south
        let finestParts = finestContains ? slotPartRange(finest, mWest, mEast, mNorth, mSouth) : nil
        if let fp = finestParts, fp.span <= 40 || sheetSlot == nil {
            return (fp.low, fp.high)
        }

        // Sample midpoint + 4 corners on the finest available LandSheet at each point (falling back to part bounds
        // per corner when a warm baked slot's sheet has not attached yet).
        var lo = Double.infinity, hi = -Double.infinity
        var coarsestLevel = LandTree.last
        var usedSheet = false
        @inline(__always) func sample(_ lon: Double, _ lat: Double, _ mx: Double, _ my: Double) {
            if let s = sheetSlot, s.rect.holds(mx, my), let sh = s.sheet, let spot = sh.spot(mercator: mx, my) {
                let h = Double(spot.height)
                if h < lo { lo = h }
                if h > hi { hi = h }
                if Int(s.key.level) < coarsestLevel { coarsestLevel = Int(s.key.level) }
                usedSheet = true
                return
            }
            var ck = LandGrid.key(LandTree.last, CLLocationCoordinate2D(latitude: lat, longitude: lon))
            var fallback: LandSlot?
            while ck.level >= LandTree.first {
                if let s = slots[ck] {
                    if fallback == nil { fallback = s }
                    if let sh = s.sheet, let spot = sh.spot(mercator: mx, my) {
                        let h = Double(spot.height)
                        if h < lo { lo = h }
                        if h > hi { hi = h }
                        if Int(ck.level) < coarsestLevel { coarsestLevel = Int(ck.level) }
                        usedSheet = true
                        return
                    }
                }
                ck = LandGrid.parent(ck)
            }
            if let fb = fallback {
                let r = slotPartRange(fb, mx, mx, my, my)
                if r.low < lo { lo = r.low }
                if r.high > hi { hi = r.high }
                if Int(fb.key.level) < coarsestLevel { coarsestLevel = Int(fb.key.level) }
            }
        }
        let mMidX = (mWest + mEast) * 0.5, mMidY = (mNorth + mSouth) * 0.5
        sample(midLon, midLat, mMidX, mMidY)
        sample(west, south, mWest, mSouth)
        sample(east, south, mEast, mSouth)
        sample(west, north, mWest, mNorth)
        sample(east, north, mEast, mNorth)
        guard lo <= hi else { return finestParts.map { ($0.low, $0.high) } }

        let err = usedSheet ? LandGrid.nominal(coarsestLevel) : 0
        // Cover ridge/gorge relief between the 5 sample points inside the cell.
        let intraCell = usedSheet ? (hi - lo) * 0.25 + 15.0 : 0
        var low = lo - err - intraCell
        var high = hi + err + intraCell
        if let fp = finestParts {
            // Intersect with the exact triangle bounds of the containing finest tile so warm baked slots
            // and bounded tiles tighten the sampled error margin without clipping any triangle vertex.
            low = max(low, fp.low)
            high = min(high, fp.high)
            if low > high { (low, high) = (fp.low, fp.high) }
        }
        return (low, high)
    }

    /// The land slots within a square, the finest first, skipping parents fully covered by four children that already have height sheets.
    func slots(in rect: MercatorRect) -> [LandSlot] {
        var queue: [LandSlot] = [], out: [LandSlot] = [], i = 0
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { if let slot = slots[TileKey(LandTree.first, x, y)], slot.rect.meets(rect) { queue.append(slot) } } }
        while i < queue.count {
            let slot = queue[i]
            i += 1
            var allChildren = true
            for q in 0..<4 {
                if let child = slots[LandGrid.child(slot.key, q)] {
                    if child.rect.meets(rect) { queue.append(child) }
                    if child.sheet == nil { allChildren = false }
                } else {
                    allChildren = false
                }
            }
            if !allChildren { out.append(slot) }
        }
        return out.reversed()
    }

    /// The land that is there within a square, the finest first (never decodes on the main thread).
    func sheets(in rect: MercatorRect) -> [LandSheet] { slots(in: rect).compactMap(\.sheet) }

    /// Whether any warm-start land slot overlapping `rect` is still waiting for its off-main height `LandSheet`.
    func hasPendingSheet(in rect: MercatorRect) -> Bool {
        guard !pendingSheets.isEmpty else { return false }
        return pendingSheets.values.contains { $0.rect.meets(rect) }
    }

    /// How far off that height may be, metres; 0 where no finer mesh exists, nil where there is no land yet.
    /// Counts only slots whose `sheet` is ready so `off(at:)` never claims fine accuracy while `height(at:)` still falls back to a coarser parent.
    func off(at p: CLLocationCoordinate2D) -> Double? {
        let land = DatedSet.land.now
        var k = LandGrid.key(LandTree.last, p), finer: TileKey?
        while k.level >= LandTree.first {
            if slots[k]?.sheet != nil {
                return finer.map { f in
                    let absent = empty.contains(f) || WorldIndex.app?.hasLand(f, day: land.day, version: land.version) == false
                    return absent ? 0 : LandGrid.nominal(Int(k.level)) * LandTree.share
                } ?? 0
            }
            (finer, k) = (k, LandGrid.parent(k))
        }
        return nil
    }
}

/// swisstopo's terrain: swissALTI3D as tiles of irregular meshes.
nonisolated struct LandSource: TileSource {
    var dated = DatedSet.land, web = TileFeed.web
    /// 130 MB decoded + 120 MB GPU-layout cache in `LandStore` = 250 MB total land disk budget. Max real `.terrain` tile ~940 KB -> 6 MB cap.
    let name = "land", limit = 130_000_000, maxBytes = 6_000_000, networkHost = "3d.geo.admin.ch"
    var version: Int { dated.start.day * 100 + LandMesh.version }
    /// (its heights are looked up in the tile itself for as long as it stands)
    var isMapped: Bool { true }
    var isLand: Bool { true }
    func proof(_ key: TileKey) -> URL? { dated.proof }
    func refused(_ key: TileKey) { dated.lost(web) }
    func url(_ k: TileKey) -> URL? {
        guard LandGrid.exists(k) else { return nil }
        let at = dated.now
        if WorldIndex.app?.hasLand(k, day: at.day, version: at.version) == false { return nil }
        return URL(string: "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/\(at.day)/\(k.level)/\(k.x)/\(k.y).terrain?v=\(at.version)")
    }
    /// The finest level that is in the app.
    static let inside = 9
    func hasInside(_ k: TileKey) -> Bool { k.level <= Self.inside && (LandOverview.app?.contains(k) ?? false) }
    func inside(_ k: TileKey) -> Data? { k.level > Self.inside ? nil : LandOverview.app?.tile(k) }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? { try LandMesh(QuantizedMesh(data), key).blob() }
}
