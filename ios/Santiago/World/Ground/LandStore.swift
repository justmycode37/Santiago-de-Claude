import CoreLocation
import Foundation
import Metal

/// The tiles of the land on the graphics chip, in parts of the world's big buffers.
final class LandStore {
    /// Where a tile's vertices and triangles are.
    struct Place { var slice: WorldArena.Slice, triangles: Int, short: Bool }
    /// The frame each place was last of use, by the place. (Not in the slots: to change one of a dictionary's values takes memory.)
    private var uses: [Int] = []

    /// Bytes of land at most.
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
            guard let sheet = await Self.open(key, blob) else { return }
            let vertices = sheet.points * MemoryLayout<LandVertex>.stride, size = vertices + sheet.corners * (sheet.short ? 2 : 4)
            while bytes + size > limit, drop(gpu) {}
            guard let slice = gpu.arena.take(size) else { return }
            let to = Memory(vertices: slice.contents.bindMemory(to: LandVertex.self, capacity: sheet.points), triangles: slice.contents + vertices)
            let steps = await Self.copy(sheet, above, to)
            bytes += slice.bytes
            // (one after the other: a tile waits until the one above it has come in, so there are never two steps at once)
            let born = max(now(), (slots[LandGrid.parent(key)]?.born ?? 0) + LandTree.fade * 0.5)
            let place = places.firstIndex { $0 == nil } ?? places.count
            if place == places.count { places.append(nil); uses.append(0) }
            places[place] = Place(slice: slice, triangles: vertices, short: sheet.short)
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
    @concurrent private nonisolated static func open(_ key: TileKey, _ blob: TileBlob) async -> LandSheet? { LandSheet(key, LandCut.apply(cuts, to: blob, key)) }
    @concurrent private nonisolated static func copy(_ sheet: LandSheet, _ above: LandSheet?, _ to: Memory) async -> LandSheet.Steps {
        sheet.blob.read(3, as: UInt8.self) { to.triangles.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        return sheet.write(to: to.vertices, above: above)
    }

    /// Gives back the tile that was of no use for longest: never one of the last frames, never one with a child that is there.
    private func drop(_ gpu: WorldGPU) -> Bool {
        var oldest: (key: TileKey, used: Int)?
        for (k, s) in slots where k.level > LandTree.first && uses[s.place] < (oldest?.used ?? gpu.ring.frame - 8) && !(0..<4).contains(where: { slots[LandGrid.child(k, $0)] != nil }) { oldest = (k, uses[s.place]) }
        guard let key = oldest?.key, let slot = slots.removeValue(forKey: key), let place = places[slot.place] else { return false }
        gpu.arena.give(place.slice, after: gpu.ring.frame)
        bytes -= place.slice.bytes
        places[slot.place] = nil
        return true
    }

    /// Down to so many bytes, what is on the screen stays.
    func shrink(to size: Int, _ gpu: WorldGPU) {
        early = [:]
        while bytes > size, drop(gpu) {}
    }

    /// Metres above the sea on the finest mesh there is; nil where there is no land (yet).
    func height(at p: CLLocationCoordinate2D) -> Double? {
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
        var k = LandGrid.key(LandTree.last, p), finer: TileKey?
        while k.level >= LandTree.first {
            if slots[k] != nil { return finer.map { empty.contains($0) ? 0 : LandGrid.nominal(Int(k.level)) * LandTree.share } ?? 0 }
            (finer, k) = (k, LandGrid.parent(k))
        }
        return nil
    }
}

/// swisstopo's terrain: swissALTI3D as tiles of irregular meshes.
nonisolated struct LandSource: TileSource {
    let name = "land", version = LandMesh.version
    let limit = 250_000_000
    /// (its heights are looked up in the tile itself for as long as it stands)
    var isMapped: Bool { true }
    /// (a file that is always there: 403 means "no such tile" as well as "not now")
    func proof(_ key: TileKey) -> URL? { URL(string: "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/layer.json") }
    func url(_ k: TileKey) -> URL? {
        LandGrid.exists(k) ? URL(string: "https://3d.geo.admin.ch/ch.swisstopo.terrain.3d/v1/20250101/\(k.level)/\(k.x)/\(k.y).terrain?v=1.43646.0") : nil
    }
    func inside(_ k: TileKey) -> Data? { k.level > 9 ? nil : LandOverview.app?.tile(k) }
    func decode(_ data: Data, _ key: TileKey) throws -> TileBlob? { try LandMesh(QuantizedMesh(data), key).blob() }
}
