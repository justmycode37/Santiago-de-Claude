import CoreLocation
import Foundation
import simd

/// How high the land is under each of the four legs of a tower (docs/cableways.md, "Legs on steep land"): `CablewayFile` has it in the middle between them only.
nonisolated struct CablewayFeet: Sendable {
    /// By the tower's place, as the file of cableways counts: in 2 millionths of a degree.
    private var known: [SIMD2<Int32>: SIMD4<Double>] = [:]
    /// Metres one is above or below the land in the middle at most: more is damaged.
    static let most = 60.0
    private static func key(_ longitude: Double, _ latitude: Double) -> SIMD2<Int32> {
        SIMD2(
            Int32((longitude * 5e5).rounded()),
            Int32((latitude * 5e5).rounded())
        )
    }

    init() {}
    /// Those of a text (`scripts/make-cableway-feet.py`); what is damaged is left out.
    init(_ text: String) {
        for line in text.split(whereSeparator: \.isNewline) where !line.hasPrefix("#") {
            let parts = line.split(separator: " "), n = parts.compactMap { Double($0) }
            guard n.count == 6, parts.count == 6, abs(n[0]) < 180, abs(n[1]) < 85,
                  n[2...].allSatisfy({ abs($0) <= Self.most * 10 }) else { continue }
            known[Self.key(n[0], n[1])] = SIMD4(n[2], n[3], n[4], n[5]) / 10
        }
    }
    /// The app's; none without an app round this.
    static func app() -> CablewayFeet {
        (Bundle.main.url(forResource: "cableway-feet", withExtension: "txt", subdirectory: "Data/Map") ?? Bundle.main
            .url(
                forResource: "cableway-feet",
                withExtension: "txt"
            ))
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }.map(CablewayFeet.init) ?? CablewayFeet()
    }

    var count: Int { known.count }
    /// Metres above the land in the middle, for the legs back left, back right, front right and front left, looking up the line; nil: not measured.
    func under(_ c: CLLocationCoordinate2D) -> SIMD4<Double>? {
        known[Self.key(c.longitude, c.latitude)]
    }
}
