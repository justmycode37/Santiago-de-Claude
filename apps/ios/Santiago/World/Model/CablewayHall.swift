import CoreLocation
import Foundation
import simd

/// A hall over the end of a cableway that swissBUILDINGS3D does not have yet: walls and a flat roof on its outline, open where the ropes go in (docs/cableways.md, "Halls").
/// `scripts/make-cableway-halls.py` has worked it out as the same bars the masts are made of.
nonisolated struct CablewayHall: Sendable {
    /// From one place to another, metres east, north and up from the hall's middle; half of its width and of its height.
    struct Bar: Sendable { var a: SIMD3<Double>, b: SIMD3<Double>, half: SIMD2<Double>, tone: CablewayMesh.Tone }
    var middle: CLLocationCoordinate2D
    /// Metres above the sea of what `Bar`'s heights are counted from (it lies under the land), metres it reaches from its middle, and its height.
    var floor: Double, wide: Double, high: Double
    var name: String, bars: [Bar] = []
    /// Metres it is seen from, a little less far than the houses round it.
    static let reach = 5500.0

    /// The halls of a text; what is damaged is left out.
    static func read(_ text: String) -> [CablewayHall] {
        var out: [CablewayHall] = [], isGood = false
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let parts = line.split(separator: " ")
            if parts.first == "hall" {
                let n = parts.dropFirst().prefix(5).compactMap { Double($0) }
                // (the bars of a damaged one go with it)
                isGood = n.count == 5 && abs(n[0]) < 180 && abs(n[1]) < 85 && (-500 ..< 10_000)
                    .contains(n[2]) && (0 ..< 500).contains(n[3]) && (0 ..< 200).contains(n[4])
                guard isGood else { continue }
                out.append(CablewayHall(
                    middle: CLLocationCoordinate2D(latitude: n[1], longitude: n[0]),
                    floor: n[2],
                    wide: n[3],
                    high: n[4],
                    name: parts.dropFirst(6).joined(separator: " ")
                ))
            } else {
                let n = parts.compactMap { Double($0) }
                guard isGood, n.count == 9, parts.count == 9, n.allSatisfy({ abs($0) < 500 }), n[6] > 0, n[7] > 0,
                      let tone = UInt8(exactly: n[8]).flatMap(CablewayMesh.Tone.init) else { continue }
                let bar = Bar(
                    a: SIMD3(n[0], n[1], n[2]),
                    b: SIMD3(n[3], n[4], n[5]),
                    half: SIMD2(n[6], n[7]),
                    tone: tone
                )
                // (one without a length has no direction)
                if simd_distance(bar.a, bar.b) > 0.01 { out[out.count - 1].bars.append(bar) }
            }
        }
        return out
    }

    /// The app's; none without an app round this.
    static func app() -> [CablewayHall] {
        (Bundle.main.url(forResource: "cableway-halls", withExtension: "txt", subdirectory: "Data/Map") ?? Bundle.main
            .url(
                forResource: "cableway-halls",
                withExtension: "txt"
            ))
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(read) ?? []
    }
}
