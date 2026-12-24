import CoreLocation
import Foundation
import Metal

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
    private var busy: Set<TileKey> = []
    /// Tiles that came before the one above them.
    private var early: [TileKey: TileBlob] = [:]
    /// When there last was no room for a tile.
    private(set) var full = -Double.infinity

    func used(_ places: [Int], _ frame: Int) { for p in places { uses[p] = frame } }
    func nothing(at k: TileKey) { empty.insert(k) }
    func isComing(_ k: TileKey) -> Bool { busy.contains(k) || early[k] != nil }

    /// Copies a tile over, away from the main thread; nothing draws from it before that is done. A tile waits for the one above it, whose heights it starts from.
    func put(_ key: TileKey, _ blob: TileBlob, _ gpu: WorldGPU, now: @escaping () -> Double, done: @escaping () -> Void) {
        guard slots[key] == nil, !busy.contains(key) else { return }
        let above = slots[LandGrid.parent(key)]?.sheet
        guard above != nil || key.level == LandTree.first else { early[key] = blob; return }
        busy.insert(key)
        Task {
            defer { busy.remove(key) }
            guard let (sheet, own) = await Self.open(key, blob) else {
                // (it is damaged: until the app starts again the coarser one stands for it)
                empty.insert(key)
                for q in 0..<4 { early[LandGrid.child(key, q)] = nil }
                done()
                return
            }
            let vertices = sheet.points * MemoryLayout<LandVertex>.stride, size = vertices + sheet.corners * (sheet.short ? 2 : 4)
            drop(to: limit - size - own, gpu)
            guard let slice = gpu.arena.take(size) else { full = now(); done(); return }
            let to = Memory(vertices: slice.contents.bindMemory(to: LandVertex.self, capacity: sheet.points), triangles: slice.contents + vertices)
            let steps = await Self.copy(sheet, above, to)
            // (the one above it is gone meanwhile: without it nothing leads to this one)
            guard key.level == LandTree.first || slots[LandGrid.parent(key)] != nil else { gpu.arena.give(slice, after: gpu.ring.frame); done(); return }
            bytes += slice.bytes + own
            // (one after the other: a tile waits until the one above it has come in, so there are never two steps at once)
            let born = max(now(), (slots[LandGrid.parent(key)]?.born ?? 0) + LandTree.fade * 0.5)
            let place = places.firstIndex { $0 == nil } ?? places.count
            if place == places.count { places.append(nil); uses.append(0) }
            places[place] = Place(slice: slice, triangles: vertices, short: sheet.short, bytes: slice.bytes + own)
            uses[place] = gpu.ring.frame
            slots[key] = LandSlot(sheet, steps: steps, place: place, born: key.level == LandTree.first ? 0 : born)
            version += 1
            for q in 0..<4 { let c = LandGrid.child(key, q); if let b = early.removeValue(forKey: c) { put(c, b, gpu, now: now, done: done) } }
            done()
        }
    }

    private nonisolated struct Memory: @unchecked Sendable { let vertices: UnsafeMutablePointer<LandVertex>, triangles: UnsafeMutableRawPointer }
    /// Where the landmarks in the app want the land lower or higher. (Read once, by the first tile, away from the main thread.)
    private nonisolated static let cuts = LandmarkPart.bundled("landmarks.json").flatMap { try? LandmarkIndex($0) }?.cuts ?? []
    /// - Returns: the tile, and the bytes it keeps in memory: its file is mapped from the disk, unless a landmark has changed it.
    @concurrent private nonisolated static func open(_ key: TileKey, _ blob: TileBlob) async -> (LandSheet, Int)? {
        let new = LandCut.apply(cuts, to: blob, key), isSame = blob.data.withUnsafeBytes { a in new.data.withUnsafeBytes { a.baseAddress == $0.baseAddress } }
        return LandSheet(key, new).map { ($0, $0.bytes + (isSame ? 0 : new.bytes)) }
    }
    @concurrent private nonisolated static func copy(_ sheet: LandSheet, _ above: LandSheet?, _ to: Memory) async -> LandSheet.Steps {
        sheet.blob.read(3, as: UInt8.self) { to.triangles.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return sheet.write(to: to.vertices, above: above)
    }

    /// Gives back the tiles that were of no use for longest, down to so many bytes: never one of the last frames, never one with a child that is there.
    /// - Parameter all: also the last frames', but for the overview in the app
    private func drop(to size: Int, _ gpu: WorldGPU, all: Bool = false) {
        guard bytes > size else { return }
        let last = all ? Int.max : gpu.ring.frame - 8, first = all ? LandSource.inside : LandTree.first
        // (one is of use whenever its children are, so they come before it)
        let old = slots.filter { $0.key.level > first && uses[$0.value.place] < last }.sorted { (uses[$0.value.place], -$0.key.level) < (uses[$1.value.place], -$1.key.level) }
        for (key, slot) in old where bytes > size && !(0..<4).contains(where: { slots[LandGrid.child(key, $0)] != nil }) {
            slots[key] = nil
            guard let place = places[slot.place] else { continue }
            gpu.arena.give(place.slice, after: gpu.ring.frame)
            bytes -= place.bytes
            places[slot.place] = nil
        }
    }

    /// Nobody sees the land.
    func clear(_ gpu: WorldGPU) {
        early = [:]
        drop(to: 0, gpu, all: true)
    }

    /// Down to so many bytes, what is on the screen stays.
    func shrink(to size: Int, _ gpu: WorldGPU) {
        early = [:]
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

    /// The land that is there within a square, the finest first.
    func sheets(in rect: MercatorRect) -> [LandSheet] {
        var out: [LandSheet] = [], i = 0
        let roots = LandGrid.bounds(LandTree.first)
        for y in roots.y { for x in roots.x { if let s = slots[TileKey(LandTree.first, x, y)]?.sheet, s.rect.meets(rect) { out.append(s) } } }
        while i < out.count {
            for q in 0..<4 { if let s = slots[LandGrid.child(out[i].key, q)]?.sheet, s.rect.meets(rect) { out.append(s) } }
            i += 1
        }
        return out.reversed()
    }

    /// How far off that height may be, metres; 0 where no finer mesh exists, nil where there is no land yet.
    func off(at p: CLLocationCoordinate2D) -> Double? {
        let landDay = DatedSet.land.now.day
        var k = LandGrid.key(LandTree.last, p), finer: TileKey?
        while k.level >= LandTree.first {
            if slots[k] != nil {
                return finer.map { f in
                    let absent = empty.contains(f) || WorldIndex.app?.hasLand(f, day: landDay) == false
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
    let name = "land", limit = 250_000_000
    var version: Int { dated.start.day * 100 + LandMesh.version }
    /// (its heights are looked up in the tile itself for as long as it stands)
    var isMapped: Bool { true }
    func proof(_ key: TileKey) -> URL? { dated.proof }
    func refused(_ key: TileKey) { dated.lost(web) }
    func url(_ k: TileKey) -> URL? {
        guard LandGrid.exists(k) else { return nil }
        let at = dated.now
        if WorldIndex.app?.hasLand(k, day: at.day) == false { return nil }
        return URL(string: "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/\(at.day)/\(k.level)/\(k.x)/\(k.y).terrain?v=\(at.version)")
    }
    /// The finest level that is in the app.
    static let inside = 9
    func hasInside(_ k: TileKey) -> Bool { k.level <= Self.inside && (LandOverview.app?.contains(k) ?? false) }
    func inside(_ k: TileKey) -> Data? { k.level > Self.inside ? nil : LandOverview.app?.tile(k) }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? { try LandMesh(QuantizedMesh(data), key).blob() }
}
