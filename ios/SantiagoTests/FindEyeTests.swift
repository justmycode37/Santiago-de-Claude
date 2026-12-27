// LOGIC_TEST
import CoreLocation
import Foundation
import simd
import Testing
@testable import Santiago

/// (Side branch only.) In which views the land tree alone, as #614 was, leaves only the app's own land under the eye; and where that would lift it or hold the tilt back when it is 90 m too high.
@MainActor struct FindEyeTests {
    @Test func whereTheEyeStandsOnCoarseLand() throws {
        let size = CGSize(width: 402, height: 874)
        var base: [TileKey: LandSlot] = [:], out = ""
        func add(_ k: TileKey, _ slots: inout [TileKey: LandSlot]) throws { if slots[k] == nil { slots[k] = LandSlot(try LandTests.sheet(k, 1) { _, _ in k.level > 9 ? 447 : 537 }, steps: .init(), place: slots.count, born: 0) } }
        for level in 6...9 { let b = LandGrid.bounds(level); for y in b.y { for x in b.x { try add(TileKey(level, x, y), &base) } } }
        for place in [CLLocationCoordinate2D(latitude: 46.5167, longitude: 6.6291), CLLocationCoordinate2D(latitude: 47.3779, longitude: 8.5403), CLLocationCoordinate2D(latitude: 46.4355, longitude: 6.9106)] {
            for zoom in [18.0, 18.5, 19, 19.5, 20] { for pitch in [20.0, 45, 60] {
                var coarse = 0, lifted = 0, held = 0, all = 0, some: [Int] = []
                for bearing in stride(from: 0.0, to: 360, by: 15) {
                    let f = WorldFrame(MapCamera(middle: place, zoom: zoom, pitch: pitch, bearing: bearing, size: size), anchor: LocalFrame(place), shift: 447, rise: 1, time: 100)
                    var slots = base, tree = LandTree()
                    for _ in 0..<20 {
                        tree.choose(f, error: 0.25, slots: slots, empty: [])
                        if tree.wishes.isEmpty { break }
                        for w in tree.wishes { try add(w.key, &slots) }
                    }
                    let foot = f.anchor.place(SIMD2(f.eye.x, f.eye.y))
                    let anchor = WorldAnchor.self
                    _ = anchor
                    func height(_ p: CLLocationCoordinate2D) -> Double? { LandStore.height(at: p, slots) }
                    all += 1
                    if let h = height(foot), h > 500 {
                        coarse += 1
                        if h + 15 - 447 > f.eye.z { lifted += 1; some.append(Int(bearing)) }
                    }
                    // (the tilt it may have at most)
                    var a = WorldAnchor()
                    _ = a.frame(for: MapCamera(middle: place, zoom: zoom, pitch: pitch, bearing: bearing, size: size), scale: 1, time: 1, step: 0, isClear: true, isShown: false) { height($0) }
                    if a.highest(MapCamera(middle: place, zoom: zoom, pitch: pitch, bearing: bearing, size: size), land: { height($0) }) < 59.5 { held += 1 }
                }
                out += "FIND \(place.latitude),\(place.longitude) zoom \(zoom) tilt \(pitch): of \(all) directions coarse under the eye \(coarse), lifted \(lifted) \(some), tilt held back \(held)\n"
            } }
        }
        print(out)
    }
}
