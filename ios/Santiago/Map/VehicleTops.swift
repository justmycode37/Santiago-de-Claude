import CoreGraphics
import Foundation
import ImageIO

/// The real vehicles from straight above, for the flat map: small pictures out of their models' files, read in the background when one is first seen.
final class VehicleTops {
    static let shared = VehicleTops()

    private var pictures: [Int: CGImage] = [:], asked: Set<String> = []
    private let files: TrafficModels.Files

    init(files: @escaping TrafficModels.Files = TrafficModels.bundled) { self.files = files }

    /// Whether the picture of a car (its number in `VehicleRoster`) is there; else it is on its way from now on.
    func has(_ car: Int) -> Bool {
        if pictures[car] != nil { return true }
        guard let fleet = VehicleRoster.shared, fleet.cars.indices.contains(car) else { return false }
        let file = fleet.cars[car].file
        guard asked.insert(file).inserted else { return false }
        let numbers = Dictionary(uniqueKeysWithValues: fleet.cars.indices.filter { fleet.cars[$0].file == file }.map { (String(fleet.cars[$0].id.dropFirst(file.count + 1)), $0) })
        Task { for (n, p) in await Self.read(file, numbers, files) { pictures[n] = p } }
        return false
    }

    func picture(_ car: Int) -> CGImage? { pictures[car] }
    func width(_ car: Int) -> Double { VehicleRoster.shared?.cars[car].width ?? 2.8 }

    @concurrent private nonisolated static func read(_ file: String, _ numbers: [String: Int], _ files: TrafficModels.Files) async -> [Int: CGImage] {
        guard let m = files(file).flatMap({ try? VehicleModel($0) }) else { return [:] }
        var out: [Int: CGImage] = [:]
        for (i, c) in m.head.cars.enumerated() {
            // (they stay packed: only the sizes that are shown are kept as pixels, by `VehicleArt`)
            guard let n = numbers[c.name], let d = try? m.top(i), let s = CGImageSourceCreateWithData(d as CFData, nil),
                  let p = CGImageSourceCreateImageAtIndex(s, 0, [kCGImageSourceShouldCache: false] as CFDictionary) else { continue }
            out[n] = p
        }
        return out
    }
}
