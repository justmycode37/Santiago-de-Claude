import CoreLocation
import Foundation
import Metal
import os

/// The tiles of the land on the graphics chip, in parts of the world's big buffers.
final class LandStore {
    /// Where a tile's vertices and triangles are.
    struct Place { var slice: WorldArena.Slice, triangles: Int, corners: Int, short: Bool, bytes: Int }
    /// The frame each place was last of use, by the place. (Not in the slots: to change one of a dictionary's values takes memory.)
    private var uses: [Int] = []

    /// Bytes of land at most: what the graphics chip reads, and what a tile keeps besides to say how high it is.
    var limit = 96 << 20
    private(set) var bytes = 0
    private(set) var places: [Place?] = []
    var slots: [TileKey: LandSlot] = [:]
    /// Reference counts of loaded descendants per ancestor key so `hasDescendant(_:)`, `LandTree.choose` and `drop(to:)` stay O(1) with skipped levels.
    private(set) var under: [TileKey: Int] = [:]
    private(set) var empty: Set<TileKey> = []
    /// Grows with every tile that comes: what stands on the land looks again.
    private(set) var version = 0
    /// Another number whenever a height, or how far off it may still be, may have become another: also when a tile turns out not to exist.
    private(set) var news = 0
    /// Recent `(version, rect)` land changes (arrivals and evictions) so callers (e.g. `BridgePart`) can skip unrelated distant land updates without scanning.
    private var changes: [(version: Int, rect: MercatorRect)] = []
    /// Minimum `since` version for which `changes` is complete; raised when entries drop off the 64-entry ring or on `clear`.
    private var changeFloor = 0
    private static let maxChanges = 64
    private var busy: Set<TileKey> = []
    /// Tiles that are there and are being baked anew onto the tile above them, and those above whose children found no room for that: tried again (`joinAgain`).
    private var joining: Set<TileKey> = [], unjoined: Set<TileKey> = [], triedAt = -Double.infinity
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
    /// For tests: called when a tile was baked anew onto the one above it, before it takes its place.
    var beforeJoin: ((TileKey) async -> Void)?

    private func takeSerial() -> UInt64 {
        nextSerial &+= 1
        return nextSerial
    }

    private func insertSlot(_ slot: LandSlot) {
        let isNew = slots[slot.key] == nil
        slots[slot.key] = slot
        if isNew, slot.key.level > LandTree.first {
            var p = LandGrid.parent(slot.key)
            while p.level >= LandTree.first {
                under[p, default: 0] += 1
                p = LandGrid.parent(p)
            }
        }
    }

    private func removeSlot(_ key: TileKey) -> LandSlot? {
        guard let removed = slots.removeValue(forKey: key) else { return nil }
        if key.level > LandTree.first {
            var p = LandGrid.parent(key)
            while p.level >= LandTree.first {
                let n = (under[p] ?? 1) - 1
                under[p] = n <= 0 ? nil : n
                p = LandGrid.parent(p)
            }
        }
        return removed
    }

    /// O(1) check whether any loaded tile exists strictly under `key`.
    func hasDescendant(_ key: TileKey) -> Bool {
        (under[key] ?? 0) > 0
    }

    /// Nearest loaded ancestor of `key` in `slots` (walks up through skipped intermediate levels to `LandTree.first`).
    private func nearestAncestor(of key: TileKey, requireSheet: Bool = false) -> LandSlot? {
        var p = key
        while p.level > LandTree.first {
            p = LandGrid.parent(p)
            if let s = slots[p], !requireSheet || s.sheet != nil { return s }
        }
        return nil
    }

    /// Baked `land-gpu` binary format version (v2 adds mapped `starts`/`touching` spatial grid and `aboveLevel` for zero-copy warm `LandSheet`, v3 the lids' grid, v4 the quays' points).
    private nonisolated static let bakedFormatVersion = 4

    /// Deterministic FNV-1a cache version hashing baked format, terrain day/version, mesh format, app build, every landmark cut polygon, the tunnels' file, the quays' and the retaining walls' so any change invalidates stale GPU-layout tiles.
    nonisolated static func cacheVersion(
        day: Int,
        version: String,
        meshVersion: Int,
        build: String,
        cuts: [LandCut],
        tunnels: UInt64 = 0,
        shores: UInt64 = 0,
        walls: UInt64 = 0
    ) -> Int {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        @inline(__always) func mix(_ v: UInt64) {
            h ^= v; h &*= 0x0000_0100_0000_01b3
        }
        @inline(__always) func mixString(_ s: String) {
            for b in s.utf8 { mix(UInt64(b)) }; mix(0xff)
        }
        mix(UInt64(bitPattern: Int64(bakedFormatVersion)))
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
        mix(tunnels)
        mix(shores)
        mix(walls)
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
        let v = cacheVersion(
            day: DatedSet.land.start.day,
            version: DatedSet.land.start.version,
            meshVersion: LandMesh.version,
            build: appBuild,
            cuts: cuts,
            tunnels: TunnelFile.appFingerprint,
            shores: ShoreFile.appFingerprint,
            walls: ShoreFile.wallsFingerprint
        )
        return versionCache.withLock { existing in
            if let existing { return existing }
            existing = v
            return v
        }
    }

    private nonisolated static var gpuVersion: Int {
        if let cached = versionCache.withLock({ $0 }) { return cached }
        let v = cacheVersion(
            day: DatedSet.land.start.day,
            version: DatedSet.land.start.version,
            meshVersion: LandMesh.version,
            build: appBuild,
            cuts: cuts,
            tunnels: TunnelFile.appFingerprint,
            shores: ShoreFile.appFingerprint,
            walls: ShoreFile.wallsFingerprint
        )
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

    /// Waits for pending asynchronous baked-mesh writes to finish on disk.
    func flushCache() {
        gpuShelf?.flush()
    }

    func used(_ places: [Int], _ frame: Int) {
        for p in places { uses[p] = frame }
    }
    func nothing(at k: TileKey) {
        if empty.insert(k).inserted { news += 1 }
        dropEarly(under: k)
    }
    func isComing(_ k: TileKey) -> Bool {
        busy.contains(k) || early[k] != nil || earlySheets[k] != nil
    }
    /// Maximum number of tiles buffered waiting for a missing parent, and the lower threshold where prediction resumes.
    static let maxEarly = 32, resumeEarly = 16
    /// True once `early` hits `maxEarly` until it drains to `resumeEarly`, stopping prediction churn without oscillating at 32.
    var isEarlyFull: Bool { earlyPaused }
    /// Count of buffered tiles awaiting a parent, exposed for tests.
    var earlyCount: Int { early.count + earlySheets.count }

    /// Some are being copied.
    var isBusy: Bool { !busy.isEmpty || !joining.isEmpty }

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
        for k in Array(early.keys) where k == ancestor || (k.level > ancestor.level && LandGrid.parent(
            k,
            up: Int(k.level - ancestor.level)
        ) == ancestor) {
            early[k] = nil
            earlySheets[k] = nil
        }
        for k in Array(earlySheets.keys) where k == ancestor || (k.level > ancestor.level && LandGrid.parent(
            k,
            up: Int(k.level - ancestor.level)
        ) == ancestor) {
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
        news += 1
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
    /// Every tile published into `slots` mounts on its nearest loaded ancestor (skipping absent intermediate levels once bundled roots/overview are in `slots`).
    /// On warm visits the pre-baked GPU-layout mesh and mapped `LandSheet` grid load straight from `land-gpu` with zero heap grid allocation.
    func put(
        _ key: TileKey,
        _ blob: TileBlob,
        _ gpu: WorldGPU,
        now: @escaping () -> Double,
        done: @escaping () -> Void
    ) {
        guard slots[key] == nil, !busy.contains(key) else { return }
        let ancestor = key.level == LandTree.first ? nil : nearestAncestor(of: key)
        guard key.level == LandTree.first || ancestor != nil else {
            bufferEarly(key, blob)
            return
        }

        if let shelf = gpuShelf, shelf.isOnDisk(key) != false {
            let preopened = earlySheets.removeValue(forKey: key)
            let gen = generation
            busy.insert(key)
            Task {
                if case let .tile(baked) = await Self.readBaked(shelf, key) {
                    let above = key.level == LandTree.first ? nil : nearestAncestor(of: key)
                    switch await Self.lookBaked(
                        key,
                        baked,
                        above: above.map { Int($0.key.level) } ?? (Int(key.level) - 1)
                    ) {
                    case let .whole(meta):
                        guard self.generation == gen, slots[key] == nil else { busy.remove(key); done(); return }
                        let currentAncestor = key.level == LandTree.first ? nil : nearestAncestor(of: key)
                        guard key.level == LandTree.first || currentAncestor != nil
                        else { busy.remove(key); done(); return }
                        let expectedAbove = currentAncestor.map { Int($0.key.level) } ?? (Int(key.level) - 1)
                        if meta.aboveLevel == expectedAbove {
                            let verticesBytes = meta.points * MemoryLayout<LandVertex>.stride
                            let indexBytes = meta.corners * (meta.short ? 2 : 4)
                            let size = verticesBytes + indexBytes
                            // Protect `key`'s ancestor chain so pre-eviction never drops the ancestor this tile is mounting onto.
                            drop(to: limit - size, gpu, keeping: key)
                            guard let slice = gpu.arena.take(size)
                            else { busy.remove(key); full = now(); done(); return }
                            let to = Memory(
                                vertices: slice.contents.bindMemory(to: LandVertex.self, capacity: meta.points),
                                triangles: slice.contents + verticesBytes
                            )
                            await Self.copyBaked(baked, to, verticesBytes: verticesBytes, indexBytes: indexBytes)
                            guard self.generation == gen, slots[key] == nil else {
                                busy.remove(key)
                                gpu.arena.give(slice, after: gpu.ring.frame)
                                done()
                                return
                            }
                            let mountedAncestor = key.level == LandTree.first ? nil : nearestAncestor(of: key)
                            guard key.level == LandTree.first || mountedAncestor != nil else {
                                busy.remove(key)
                                gpu.arena.give(slice, after: gpu.ring.frame)
                                done()
                                return
                            }
                            let mountedAbove = mountedAncestor.map { Int($0.key.level) } ?? (Int(key.level) - 1)
                            if meta.aboveLevel == mountedAbove {
                                busy.remove(key)
                                bytes += slice.bytes
                                let born = max(now(), (mountedAncestor?.born ?? 0) + LandTree.fade * 0.5)
                                let place = places.firstIndex { $0 == nil } ?? places.count
                                if place == places.count { places.append(nil); uses.append(0) }
                                places[place] = Place(
                                    slice: slice,
                                    triangles: verticesBytes,
                                    corners: meta.corners,
                                    short: meta.short,
                                    bytes: slice.bytes
                                )
                                uses[place] = gpu.ring.frame
                                let serial = takeSerial()
                                var slot = LandSlot(
                                    key: key,
                                    low: meta.low,
                                    range: meta.range,
                                    parts: meta.parts,
                                    corners: meta.corners,
                                    steps: meta.steps,
                                    place: place,
                                    born: key.level == LandTree.first ? 0 : born,
                                    serial: serial,
                                    aboveLevel: meta.aboveLevel
                                )
                                if beforeWarmSheetAttach == nil {
                                    // Zero-copy `LandSheet` backed directly by the validated mapped `land-gpu` blob: ready in the very same frame!
                                    slot.sheet = meta.sheet
                                    insertSlot(slot)
                                    if bytes > limit { drop(to: limit, gpu) }
                                    bumpVersion(in: slot.rect)
                                    cascadeDescendants(of: key, gpu: gpu, now: now, done: done)
                                    rebakeDirectChildren(of: slot, gpu: gpu, now: now, done: done)
                                    done()
                                } else {
                                    // Test hook path: defer attaching the zero-copy sheet until `beforeWarmSheetAttach` resumes.
                                    insertSlot(slot)
                                    if bytes > limit { drop(to: limit, gpu) }
                                    bumpVersion(in: slot.rect)
                                    cascadeDescendants(of: key, gpu: gpu, now: now, done: done)
                                    done()
                                    pendingSheets[key] = (serial, slot.rect)
                                    let hook = beforeWarmSheetAttach
                                    Task { [weak self] in
                                        if let hook { await hook() }
                                        guard let self else { return }
                                        if self.pendingSheets[key]?.serial == serial { self.pendingSheets[key] = nil }
                                        guard var cur = self.slots[key], cur.serial == serial else { return }
                                        cur.sheet = meta.sheet
                                        self.slots[key] = cur
                                        self.bumpVersion(in: cur.rect)
                                        self.cascadeDescendants(of: key, gpu: gpu, now: now, done: done)
                                        self.rebakeDirectChildren(of: cur, gpu: gpu, now: now, done: done)
                                        if key.level > LandTree.first,
                                           let directParent = self.slots[LandGrid.parent(key)],
                                           directParent.sheet != nil, cur.aboveLevel != Int(directParent.key.level)
                                        {
                                            self.rebakeDirectChildren(of: directParent, gpu: gpu, now: now, done: done)
                                        }
                                        done()
                                    }
                                }
                                return
                            }
                            // Nearest ancestor changed while copying baked vertices: give slice back and re-bake against the current ancestor.
                            gpu.arena.give(slice, after: gpu.ring.frame)
                        }
                    case .joinedToAnother: break // (made anew below, into the same file)
                    case .damaged: await Self.removeBaked(shelf, key)
                    }
                }
                busy.remove(key)
                guard self.generation == gen else { done(); return }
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

    private func putStandard(
        _ key: TileKey,
        _ blob: TileBlob,
        _ gpu: WorldGPU,
        now: @escaping () -> Double,
        done: @escaping () -> Void
    ) {
        guard slots[key] == nil, !busy.contains(key) else { return }
        let aboveSlot = key.level == LandTree.first ? nil : nearestAncestor(of: key, requireSheet: true)
        guard key.level == LandTree.first || aboveSlot != nil else {
            bufferEarly(key, blob)
            return
        }
        let preopened = earlySheets.removeValue(forKey: key)
        let gen = generation
        busy.insert(key)
        let shelf = gpuShelf
        let aboveLevel = aboveSlot.map { Int($0.key.level) } ?? (Int(key.level) - 1)
        Task {
            defer { busy.remove(key) }
            let opened: (sheet: LandSheet, own: Int)?
            if let preopened { opened = preopened } else { opened = await Self.open(key, blob) }
            guard self.generation == gen else { done(); return }
            guard let (sheet, own) = opened else {
                // (it is damaged: until the app starts again the coarser one stands for it)
                nothing(at: key)
                done()
                return
            }
            let vertices = sheet.points * MemoryLayout<LandVertex>.stride,
                size = vertices + sheet.corners * (sheet.short ? 2 : 4)
            drop(to: limit - size - own, gpu, keeping: key)
            guard let slice = gpu.arena.take(size) else { full = now(); done(); return }
            let to = Memory(
                vertices: slice.contents.bindMemory(to: LandVertex.self, capacity: sheet.points),
                triangles: slice.contents + vertices
            )
            let steps = await Self.copy(sheet, aboveSlot, to, shelf: shelf, key: key, aboveLevel: aboveLevel)
            let mountedAncestor = key.level == LandTree.first ? nil : nearestAncestor(of: key)
            guard self.generation == gen, key.level == LandTree.first || mountedAncestor != nil else { gpu.arena.give(
                slice,
                after: gpu.ring.frame
            ); done(); return }
            bytes += slice.bytes + own
            let born = max(now(), (mountedAncestor?.born ?? 0) + LandTree.fade * 0.5)
            let place = places.firstIndex { $0 == nil } ?? places.count
            if place == places.count { places.append(nil); uses.append(0) }
            places[place] = Place(
                slice: slice,
                triangles: vertices,
                corners: sheet.corners,
                short: sheet.short,
                bytes: slice.bytes + own
            )
            uses[place] = gpu.ring.frame
            // (standing by itself it is on its own level: the tile above joins it when it comes anew)
            let newSlot = LandSlot(
                sheet,
                steps: steps,
                place: place,
                born: key.level == LandTree.first ? 0 : born,
                serial: takeSerial(),
                aboveLevel: steps.isAlone ? Int(key.level) : aboveLevel
            )
            insertSlot(newSlot)
            if bytes > limit { drop(to: limit, gpu) }
            bumpVersion(in: sheet.rect)
            cascadeDescendants(of: key, gpu: gpu, now: now, done: done)
            rebakeDirectChildren(of: newSlot, gpu: gpu, now: now, done: done)
            // If this tile's immediate parent arrived while it was baking against a coarser ancestor, re-bake against the immediate parent now.
            if key.level > LandTree.first, let directParent = slots[LandGrid.parent(key)], directParent.sheet != nil,
               aboveLevel != Int(directParent.key.level)
            {
                rebakeDirectChildren(of: directParent, gpu: gpu, now: now, done: done)
            }
            done()
        }
    }

    /// Re-bakes any already-loaded direct child that was previously mounted onto a coarser ancestor (`aboveLevel != parent.key.level`)
    /// so its distance-morph heights and normals match `parent`. It does not come in again (`born` stays), and goes over to its parent little by little (`joined`).
    /// Its own heights stay as they are: `version` does not grow, and nothing that stands on it has to look again.
    private func rebakeDirectChildren(
        of parent: LandSlot,
        gpu: WorldGPU,
        now: @escaping () -> Double,
        done: @escaping () -> Void
    ) {
        guard let parentSheet = parent.sheet, parent.key.level < LandTree.last else { return }
        let parentLevel = Int(parent.key.level), shelf = gpuShelf
        for q in 0 ..< 4 {
            let cKey = LandGrid.child(parent.key, q)
            guard let child = slots[cKey], child.aboveLevel != parentLevel, let childSheet = child.sheet,
                  !joining.contains(cKey) else { continue }
            let childSerial = child.serial
            joining.insert(cKey)
            Task {
                defer { joining.remove(cKey) }
                let vertices = childSheet.points * MemoryLayout<LandVertex>.stride,
                    size = vertices + childSheet.corners * (childSheet.short ? 2 : 4)
                drop(to: limit - size, gpu, keeping: cKey)
                guard let slice = gpu.arena.take(size) else { unjoined.insert(parent.key); return }
                let to = Memory(
                    vertices: slice.contents.bindMemory(to: LandVertex.self, capacity: childSheet.points),
                    triangles: slice.contents + vertices
                )
                let steps = await Self.copy(childSheet, parent, to, shelf: shelf, key: cKey, aboveLevel: parentLevel)
                if let beforeJoin { await beforeJoin(cKey) }
                // (It counts that both are the same land as before. The one above may have been baked anew itself meanwhile, and the overview's stay when all else goes: nobody would come back for this one.)
                // (and nothing found on the one above is no reason to leave the one it is on)
                guard !steps.isAlone, let curChild = slots[cKey], curChild.serial == childSerial,
                      slots[parent.key]?.sheet === parentSheet
                else {
                    gpu.arena.give(slice, after: gpu.ring.frame)
                    done()
                    return
                }
                let oldPlaceIndex = curChild.place
                let oldPlace = places[oldPlaceIndex]
                let ownBytes = max(0, (oldPlace?.bytes ?? 0) - (oldPlace?.slice.bytes ?? 0))
                let newPlaceIndex = places.firstIndex { $0 == nil } ?? places.count
                if newPlaceIndex == places.count { places.append(nil); uses.append(0) }
                places[newPlaceIndex] = Place(
                    slice: slice,
                    triangles: vertices,
                    corners: childSheet.corners,
                    short: childSheet.short,
                    bytes: slice.bytes + ownBytes
                )
                uses[newPlaceIndex] = max(uses[oldPlaceIndex], gpu.ring.frame)
                bytes += slice.bytes + ownBytes
                if let oldPlace {
                    gpu.arena.give(oldPlace.slice, after: gpu.ring.frame)
                    bytes -= oldPlace.bytes
                    places[oldPlaceIndex] = nil
                }
                var joined = LandSlot(
                    childSheet,
                    steps: steps,
                    place: newPlaceIndex,
                    born: curChild.born,
                    serial: takeSerial(),
                    aboveLevel: parentLevel
                )
                joined.joined = now()
                slots[cKey] = joined
                if bytes > limit { drop(to: limit, gpu) }
                done()
            }
        }
    }

    /// Once there may be room again: the children that found none when their parent came. (New land comes first: this never says that the memory is `full`.)
    func joinAgain(_ gpu: WorldGPU, now: @escaping () -> Double, done: @escaping () -> Void) {
        guard !unjoined.isEmpty, now() - triedAt >= gpu.arena.pause else { return }
        triedAt = now()
        let parents = unjoined
        unjoined = []
        for k in parents {
            if let parent = slots[k] { rebakeDirectChildren(of: parent, gpu: gpu, now: now, done: done) }
        }
    }

    /// Releases any buffered `early` descendants under `key` (coarsest first) once an ancestor enters `slots`.
    private func cascadeDescendants(
        of key: TileKey,
        gpu: WorldGPU,
        now: @escaping () -> Double,
        done: @escaping () -> Void
    ) {
        guard !early.isEmpty else { return }
        let ready = early.keys
            .filter { $0.level > key.level && LandGrid.parent($0, up: Int($0.level - key.level)) == key }
            .sorted { $0.level < $1.level }
        for c in ready {
            if let b = early.removeValue(forKey: c) { put(c, b, gpu, now: now, done: done) }
        }
    }

    private nonisolated struct Memory: @unchecked Sendable { let vertices: UnsafeMutablePointer<LandVertex>,
                                                                 triangles: UnsafeMutableRawPointer
    }
    nonisolated struct BakedMeta: Sendable {
        let low: Float, range: Float, points: Int, corners: Int, short: Bool, aboveLevel: Int
        let steps: LandSheet.Steps, parts: [LandMesh.Part], sheet: LandSheet
    }
    /// Where the landmarks in the app want the land lower or higher. (Made once, by the first tile, away from the main thread.)
    private nonisolated static let cuts = LandmarkPart.app?.cuts ?? []
    /// The app's walls that change something of a tile's land: the quays, and the retaining walls beside railways.
    nonisolated static func shores(near key: TileKey) -> [ShoreLine] {
        let rect = LandGrid.rect(key), level = Int(key.level)
        return (ShoreIndex.app?.lines(in: rect, level: level) ?? []) +
            (ShoreIndex.walls?.lines(in: rect, level: level) ?? [])
    }
    /// - Returns: the tile, and the bytes it keeps in memory: its file is mapped from the disk, unless a landmark or a tunnel's mouth has changed it.
    @concurrent private nonisolated static func open(_ key: TileKey,
                                                     _ blob: TileBlob) async -> (sheet: LandSheet, own: Int)?
    {
        let index = key.level < LandCut.first ? nil : TunnelIndex.app, rect = LandGrid.rect(key), level = Int(key.level)
        let mouths = index?.changes(in: rect, level: level) ?? (cuts: [], tubes: [])
        let new = LandCut.apply(cuts + mouths.cuts, tubes: mouths.tubes, shores: shores(near: key), to: blob, key),
            isSame = blob.data.withUnsafeBytes { a in new.data.withUnsafeBytes { a.baseAddress == $0.baseAddress } }
        return LandSheet(key, new).map { ($0, $0.bytes + (isSame ? 0 : new.bytes)) }
    }
    @concurrent private nonisolated static func readBaked(_ shelf: TileShelf, _ key: TileKey) async -> TileShelf
        .Kept?
    {
        shelf.read(
            key,
            isMapped: true
        )
    }
    @concurrent private nonisolated static func removeBaked(_ shelf: TileShelf, _ key: TileKey) async {
        shelf.remove(key)
    }
    @concurrent private nonisolated static func lookBaked(_ key: TileKey, _ blob: TileBlob,
                                                          above: Int) async -> Baked
    {
        look(
            key,
            blob,
            above: above
        )
    }

    /// A tile in its file: `joinedToAnother` goes over to a tile of another level than the one that is above it now.
    nonisolated enum Baked: Sendable { case whole(BakedMeta), joinedToAnother, damaged }
    /// - Parameter above: the level of the tile above it
    nonisolated static func look(_ key: TileKey, _ blob: TileBlob, above: Int) -> Baked {
        // (asked first: to look through all its points and triangles takes long, and would be for nothing)
        if blob.read(0, as: Float.self, { $0.count == 12 && $0[8] != Float(above) }) { return .joinedToAnother }
        return parseBaked(key, blob).map { .whole($0) } ?? .damaged
    }

    private nonisolated static func parseBaked(_ key: TileKey, _ blob: TileBlob) -> BakedMeta? {
        let head = blob.array(0, as: Float.self), parts = blob.array(1, as: LandMesh.Part.self)
        guard head.count == 12, parts.count == 17, head.allSatisfy(\.isFinite) else { return nil }
        guard head[1] > 0, (3 ... 1e7).contains(head[2]), (3 ... 1e8).contains(head[3]),
              head[4] >= 0, head[5] >= 0, head[6] >= 0,
              (4 ... 64).contains(head[7]), (0 ... Float(LandTree.last)).contains(head[8]), (0 ... 64).contains(
                  head[9]
              ),
              (0 ... head[2]).contains(head[10]) else { return nil }
        let points = Int(head[2]), corners = Int(head[3]), short = points <= LandMesh.narrow
        let squares = Int(head[7]), aboveLevel = Int(head[8]), lidSquares = Int(head[9]), lidPoint = Int(head[10])
        let surfaceCorners = Int(parts[16].first), skirtEnd = surfaceCorners + Int(parts[16].count)
        guard points > 2, corners >= 3, surfaceCorners <= corners, surfaceCorners % 3 == 0,
              blob.size(2) == points * MemoryLayout<LandVertex>.stride,
              blob.size(3) == corners * (short ? 2 : 4),
              parts.allSatisfy({
                  Int($0.first) + Int($0.count) <= corners &&
                      $0.west.isFinite && $0.east.isFinite && $0.north.isFinite && $0.south.isFinite &&
                      ($0.count == 0 || ($0.low.isFinite && $0.high.isFinite))
              }) else { return nil }
        /// Whether two blocks are a grid of so many squares a side over some of the triangles.
        func isGrid(_ block: Int, _ squares: Int, of triangles: Range<Int>) -> Bool {
            let startsCount = squares * squares + 1, touchingCount = blob.size(block + 1) / 4
            // (one that touches nothing finds nothing: neither the land nor the lids are ever without a triangle)
            guard blob.size(block) == startsCount * 4, blob.size(block + 1) == touchingCount * 4,
                  (1 ... LandSheet.most).contains(touchingCount) else { return false }
            let isEven = blob.read(block, as: UInt32.self) { st in
                guard st.count == startsCount, st[0] == 0,
                      Int(st[startsCount - 1]) == touchingCount else { return false }
                for i in 0 ..< (startsCount - 1) where st[i] > st[i + 1] { return false }
                return true
            }
            guard isEven else { return false }
            let (first, end) = (UInt32(triangles.lowerBound), UInt32(triangles.upperBound))
            return blob.read(block + 1, as: UInt32.self) { to in
                for i in 0 ..< touchingCount where to[i] < first || to[i] >= end { return false }
                return true
            }
        }
        guard isGrid(4, squares, of: 0 ..< surfaceCorners / 3) else { return nil }
        // (what lies behind the skirt are the lids: they have a grid of their own, and only they)
        let hasLids = skirtEnd < corners
        guard blob.size(LandSheet.keptQuays) % 4 == 0, hasLids == (lidSquares > 0),
              hasLids ? skirtEnd % 3 == 0 && corners % 3 == 0 && isGrid(
                  6,
                  lidSquares,
                  of: skirtEnd / 3 ..< corners / 3
              ) : blob.size(6) == 0 && blob.size(7) == 0 else { return nil }
        // (a quay's face is marked there, `LandVertex.masonry`)
        let south: UInt16 = blob.size(LandSheet.keptQuays) > 0 ? .max : 32767
        var valid = true
        blob.read(2, as: LandVertex.self) { verts in
            if short {
                blob.read(3, as: UInt16.self) { idx in
                    for i in 0 ..< corners {
                        let c = Int(idx[i])
                        if c >= points || (i < surfaceCorners || i >= skirtEnd) &&
                            (verts[c].x > 32767 || verts[c].y > south) { valid = false; return }
                    }
                }
            } else {
                blob.read(3, as: UInt32.self) { idx in
                    for i in 0 ..< corners {
                        let c = Int(idx[i])
                        if c >= points || (i < surfaceCorners || i >= skirtEnd) &&
                            (verts[c].x > 32767 || verts[c].y > south) { valid = false; return }
                    }
                }
            }
        }
        guard valid else { return nil }
        let sheet = LandSheet(
            baked: key,
            blob: blob,
            low: head[0],
            range: head[1],
            parts: parts,
            points: points,
            corners: corners,
            short: short,
            squares: squares,
            lidSquares: lidSquares,
            lidPoint: lidPoint
        )
        return BakedMeta(
            low: head[0],
            range: head[1],
            points: points,
            corners: corners,
            short: short,
            aboveLevel: aboveLevel,
            steps: LandSheet.Steps(usual: head[4], most: head[5], edge: head[6]),
            parts: parts,
            sheet: sheet
        )
    }

    @concurrent private nonisolated static func copyBaked(
        _ blob: TileBlob,
        _ to: Memory,
        verticesBytes: Int,
        indexBytes: Int
    ) async {
        blob.read(2, as: UInt8.self) { if let p = $0.baseAddress { UnsafeMutableRawPointer(to.vertices).copyMemory(
            from: p,
            byteCount: verticesBytes
        ) } }
        blob.read(3, as: UInt8.self) { if let p = $0.baseAddress { to.triangles.copyMemory(
            from: p,
            byteCount: indexBytes
        ) } }
    }

    @concurrent private nonisolated static func copy(
        _ sheet: LandSheet,
        _ aboveSlot: LandSlot?,
        _ to: Memory,
        shelf: TileShelf?,
        key: TileKey,
        aboveLevel: Int
    ) async -> LandSheet.Steps {
        sheet.blob.read(3, as: UInt8.self) { to.triangles.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        let steps = sheet.write(to: to.vertices, above: aboveSlot?.sheet)
        // (one that stands by itself although there is a tile above it is not kept like that: the next time it is joined)
        if let shelf, !steps.isAlone,
           let baked = try? bake(sheet, to.vertices, steps, aboveLevel: aboveLevel)
        { shelf.writeAsync(
            key,
            baked
        ) }
        return steps
    }

    /// The file of a tile as the graphics chip has it (`land-gpu`): head, parts, vertices, corners, the two grids that find a place on it, and the points that are a quay's, if it has any.
    nonisolated static func bake(
        _ sheet: LandSheet,
        _ vertices: UnsafePointer<LandVertex>,
        _ steps: LandSheet.Steps,
        aboveLevel: Int
    ) throws -> TileBlob {
        var w = TileBlob.Writer()
        w.add([
            sheet.low,
            sheet.range,
            Float(sheet.points),
            Float(sheet.corners),
            steps.usual,
            steps.most,
            steps.edge,
            Float(sheet.squares),
            Float(aboveLevel),
            Float(sheet.lidSquares),
            Float(sheet.lidPoint),
            0
        ])
        w.add(sheet.parts)
        w.add(Array(UnsafeBufferPointer(start: vertices, count: sheet.points)))
        sheet.blob.read(3, as: UInt8.self) { w.add(Array($0)) }
        for grid in [sheet.grid, sheet.lidGrid] {
            w.add(grid.starts)
            w.add(grid.touching)
        }
        if sheet.hasQuays { w.add(sheet.quays) }
        return try w.blob()
    }
    /// The tile in such a file; nil: it is damaged.
    nonisolated static func unbake(_ key: TileKey, _ blob: TileBlob) -> LandSheet? {
        parseBaked(key, blob)?.sheet
    }

    /// Gives back the tiles that were of no use for longest, down to so many bytes: never one of the last frames, never one with a loaded descendant (or an ancestor of `keeping`).
    /// - Parameter all: also the last frames', but for the overview in the app
    private func drop(to size: Int, _ gpu: WorldGPU, all: Bool = false, keeping keepKey: TileKey? = nil) {
        let earlyBytes = earlySheets.values.reduce(0) { $0 + $1.own }
        if bytes + earlyBytes > size, !earlySheets.isEmpty { earlySheets = [:] }
        guard bytes > size else { return }
        let last = all ? Int.max : gpu.ring.frame - 8, first = all ? LandSource.inside : LandTree.first
        // (one is of use whenever its descendants are, so finest go first)
        let old = slots.filter { $0.key.level > first && uses[$0.value.place] < last }.sorted { (
            uses[$0.value.place],
            -$0.key.level
        ) < (uses[$1.value.place], -$1.key.level) }
        for (key, slot) in old where bytes > size && !hasDescendant(key) {
            if let keepKey, keepKey == key || (keepKey.level > key.level && LandGrid.parent(
                keepKey,
                up: Int(keepKey.level - key.level)
            ) == key) { continue }
            _ = removeSlot(key)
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
        unjoined = []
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
    func makeRoom(_ size: Int, _ gpu: WorldGPU) {
        drop(to: bytes - size, gpu)
    }

    /// Metres above the sea on the finest mesh there is; nil where there is no land (yet).
    func height(at p: CLLocationCoordinate2D) -> Double? {
        Self.height(at: p, slots)
    }
    nonisolated static func height(at p: CLLocationCoordinate2D, _ slots: [TileKey: LandSlot]) -> Double? {
        var k = LandGrid.key(LandTree.last, p)
        while k.level >= LandTree.first {
            if let s = slots[k]?
                .sheet
            {
                return s.spot(mercator: LocalFrame.x(p.longitude), LocalFrame.y(p.latitude)).map { Double($0.height) }
            }
            k = LandGrid.parent(k)
        }
        return nil
    }

    /// O(1) conservative terrain elevation bounds `(low, high)` in metres above sea level over a degree rectangle.
    /// Unions exact 1/16th triangle-part AABBs across the 1–4 finest covering slots (zero `LandSheet.spot` mesh walks)
    /// and widens each by its slot's nominal quantization error so every triangle inside the cell is guaranteed enclosed.
    func heightRange(west: Double, south: Double, east: Double, north: Double) -> (low: Double, high: Double)? {
        Self.heightRange(west: west, south: south, east: east, north: north, slots)
    }

    /// Same as `heightRange`, plus `isCoarse == true` whenever any covering tile is still coarse (`<= z10`, error `>= 75 m`).
    func cellHeights(west: Double, south: Double, east: Double,
                     north: Double) -> (low: Double, high: Double, isCoarse: Bool)?
    {
        Self.cellHeights(west: west, south: south, east: east, north: north, slots)
    }

    nonisolated static func heightRange(
        west: Double,
        south: Double,
        east: Double,
        north: Double,
        _ slots: [TileKey: LandSlot]
    ) -> (low: Double, high: Double)? {
        rangeBounds(west: west, south: south, east: east, north: north, slots, tightenCoarse: false).map { (
            $0.low,
            $0.high
        ) }
    }

    nonisolated static func cellHeights(
        west: Double,
        south: Double,
        east: Double,
        north: Double,
        _ slots: [TileKey: LandSlot]
    ) -> (low: Double, high: Double, isCoarse: Bool)? {
        rangeBounds(west: west, south: south, east: east, north: north, slots, tightenCoarse: true)
    }

    private nonisolated static func rangeBounds(
        west: Double,
        south: Double,
        east: Double,
        north: Double,
        _ slots: [TileKey: LandSlot],
        tightenCoarse: Bool
    ) -> (low: Double, high: Double, isCoarse: Bool)? {
        guard !slots.isEmpty else { return nil }
        let wLon = min(west, east), eLon = max(west, east), sLat = min(south, north), nLat = max(south, north)
        let mWest = LocalFrame.x(wLon), mEast = LocalFrame.x(eLon)
        let mNorth = LocalFrame.y(nLat), mSouth = LocalFrame.y(sLat)

        @inline(__always) func slotPartRange(
            _ s: LandSlot,
            _ xWest: Double,
            _ xEast: Double,
            _ yNorth: Double,
            _ ySouth: Double
        ) -> (low: Double, high: Double) {
            let invW = Double(LandMesh.full) / max(s.rect.width, 1e-12)
            let invH = Double(LandMesh.full) / max(s.rect.height, 1e-12)
            let x0 = Float(max(0, min(Double(LandMesh.full), (xWest - s.rect.west) * invW)))
            let x1 = Float(max(0, min(Double(LandMesh.full), (xEast - s.rect.west) * invW)))
            let y0 = Float(max(0, min(Double(LandMesh.full), (yNorth - s.rect.north) * invH)))
            let y1 = Float(max(0, min(Double(LandMesh.full), (ySouth - s.rect.north) * invH)))
            var lo = Float.infinity, hi = -Float.infinity
            for i in 0 ..< min(16, s.parts.count) {
                let p = s.parts[i]
                if p.count > 0, p.east >= x0, p.west <= x1, p.south >= y0, p.north <= y1 {
                    if p.low < lo { lo = p.low }
                    if p.high > hi { hi = p.high }
                }
            }
            if lo > hi { (lo, hi) = (s.low, s.low + s.range) }
            let err = LandGrid.nominal(Int(s.key.level))
            // On coarse/mid terrain (<= z11, where a sixteenth is >= 2.4 km), tighten steep Alpine/hill boxes to the 5-point local cell surface ± nominal error
            // so a valley cell does not inherit a 2 km mountain wall beside it before fine terrain arrives.
            if tightenCoarse, s.key.level <= 11, Double(hi - lo) > 120, let sheet = s.sheet {
                let xMid = (xWest + xEast) * 0.5, yMid = (yNorth + ySouth) * 0.5
                var sLo = Double.infinity, sHi = -Double.infinity
                @inline(__always) func probe(_ x: Double, _ y: Double) {
                    if let spot = sheet.spot(mercator: x, y) {
                        let h = Double(spot.height)
                        if h < sLo { sLo = h }
                        if h > sHi { sHi = h }
                    }
                }
                probe(xMid, yMid)
                probe(xWest, yNorth); probe(xEast, yNorth)
                probe(xWest, ySouth); probe(xEast, ySouth)
                if sLo <= sHi {
                    return (max(Double(lo), sLo) - err, min(Double(hi), sHi) + err)
                }
            }
            return (Double(lo) - err, Double(hi) + err)
        }

        // Finest level at which `[wLon..eLon] × [sLat..nLat]` fits inside at most 2×2 tiles: covers every square metre with 1–4 slots and zero interior gaps.
        var level = LandTree.last
        var kSW = LandGrid.key(level, CLLocationCoordinate2D(latitude: sLat, longitude: wLon))
        var kNE = LandGrid.key(level, CLLocationCoordinate2D(latitude: nLat, longitude: eLon))
        while level > LandTree.first, abs(Int(kNE.x) - Int(kSW.x)) > 1 || abs(Int(kNE.y) - Int(kSW.y)) > 1 {
            level -= 1
            kSW = LandGrid.parent(kSW)
            kNE = LandGrid.parent(kNE)
        }
        let xMin = min(Int(kSW.x), Int(kNE.x)), xMax = max(Int(kSW.x), Int(kNE.x))
        let yMin = min(Int(kSW.y), Int(kNE.y)), yMax = max(Int(kSW.y), Int(kNE.y))

        var lo = Double.infinity, hi = -Double.infinity
        var isCoarse = false
        var s0: TileKey?, s1: TileKey?, s2: TileKey?
        for ty in yMin ... yMax {
            for tx in xMin ... xMax {
                var k = TileKey(level, tx, ty)
                while k.level >= LandTree.first {
                    if let slot = slots[k] {
                        if slot.key.level <= 10 { isCoarse = true }
                        if k != s0 && k != s1 && k != s2 {
                            if s0 == nil { s0 = k } else if s1 == nil { s1 = k } else if s2 == nil { s2 = k }
                            let cw = max(mWest, slot.rect.west), ce = max(cw, min(mEast, slot.rect.east))
                            let cn = max(mNorth, slot.rect.north), cs = max(cn, min(mSouth, slot.rect.south))
                            let r = slotPartRange(slot, cw, ce, cn, cs)
                            if r.low < lo { lo = r.low }
                            if r.high > hi { hi = r.high }
                        }
                        break
                    }
                    k = LandGrid.parent(k)
                }
            }
        }
        return lo <= hi ? (lo, hi, isCoarse) : nil
    }

    /// The land slots within a square, the finest first, skipping parents fully covered by four direct children that already have height sheets.
    /// Goes down to wherever any tile is loaded so tiles mounted across skipped intermediate levels are always returned.
    func slots(in rect: MercatorRect) -> [LandSlot] {
        Self.slots(in: rect, slots, under: under)
    }
    nonisolated static func slots(in rect: MercatorRect, _ slots: [TileKey: LandSlot],
                                  under: [TileKey: Int]) -> [LandSlot]
    {
        keys(in: rect, under: under).compactMap { slots[$0] }
            .filter { slot in
                slot.rect.meets(rect) && !(0 ..< 4).allSatisfy { slots[LandGrid.child(slot.key, $0)]?.sheet != nil }
            }
            .sorted { ($0.key.level, $0.key.x, $0.key.y) > ($1.key.level, $1.key.x, $1.key.y) }
    }
    /// The tiles a square meets, from the coarsest down to below the last that has any under it: for a square of stops a few dozen, of all the hundreds that are loaded.
    nonisolated static func keys(in rect: MercatorRect, under: [TileKey: Int]) -> [TileKey] {
        // (a hair further out: whether one on the edge meets it is told by its own square)
        let hair = 1e-12
        func place(_ x: Double, _ y: Double) -> CLLocationCoordinate2D {
            CLLocationCoordinate2D(
                latitude: atan(sinh(.pi * (1 - 2 * y))) * 180 / .pi,
                longitude: x * 360 - 180
            )
        }
        let a = place(max(0, rect.west - hair), min(1, rect.south + hair)), b = place(
            min(1, rect.east + hair),
            max(0, rect.north - hair)
        )
        let ends = (LandTree.first ... LandTree.last).map { (from: LandGrid.key($0, a), to: LandGrid.key($0, b)) }, (
            from,
            to
        ) = ends[0]
        guard from.x <= to.x, from.y <= to.y else { return [] }
        var all = (from.y ... to.y).flatMap { y in (from.x ... to.x).map { TileKey(level: from.level, x: $0, y: y) } },
            next = 0
        while next < all.count {
            let k = all[next]
            next += 1
            guard under[k] != nil, k.level < LandTree.last else { continue }
            let (from, to) = ends[Int(k.level) + 1 - LandTree.first]
            for q in 0 ..< 4 {
                let c = LandGrid.child(k, q)
                if c.x >= from.x, c.x <= to.x, c.y >= from.y, c.y <= to.y { all.append(c) }
            }
        }
        return all
    }

    /// The land that is there within a square, the finest first (never decodes on the main thread).
    func sheets(in rect: MercatorRect) -> [LandSheet] {
        slots(in: rect).compactMap(\.sheet)
    }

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
                    let absent = empty.contains(f) || WorldIndex.app?
                        .hasLand(f, day: land.day, version: land.version) == false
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
    /// (its heights are looked up in the tile itself for as long as it stands; `LandStore.put` copies GPU bytes off-main so delivery is unthrottled)
    var isMapped: Bool { true }
    var countsTowardUpload: Bool { false }
    var isLand: Bool { true }
    func proof(_ key: TileKey) -> URL? {
        dated.proof
    }
    func refused(_ key: TileKey) {
        dated.lost(web)
    }
    func url(_ k: TileKey) -> URL? {
        guard LandGrid.exists(k) else { return nil }
        let at = dated.now
        if WorldIndex.app?.hasLand(k, day: at.day, version: at.version) == false { return nil }
        return URL(
            string: "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/\(at.day)/\(k.level)/\(k.x)/\(k.y).terrain?v=\(at.version)"
        )
    }
    /// The finest level that is in the app.
    static let inside = 9
    func hasInside(_ k: TileKey) -> Bool {
        k.level <= Self.inside && (LandOverview.app?.contains(k) ?? false)
    }
    func inside(_ k: TileKey) -> Data? {
        k.level > Self.inside ? nil : LandOverview.app?.tile(k)
    }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? {
        try LandMesh(QuantizedMesh(data), key).blob()
    }
}
