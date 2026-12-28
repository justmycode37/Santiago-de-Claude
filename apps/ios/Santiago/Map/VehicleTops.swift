import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import UIKit

/// The real vehicles from straight above, for the flat map: small pictures out of their models' files, read and unpacked in the background when one is first seen, two files at a time.
/// `VehicleArt` keeps what it has drawn of them; so these are only needed when a size is drawn anew, and those not seen for a while go when they are too many.
final class VehicleTops {
    static let shared = VehicleTops()

    private enum File { case reading, broken(Double), there([Int: CGImage], bytes: Int) }
    private var all: [String: File] = [:], used: [String: Double] = [:], reading = 0
    /// Bytes of all pictures, and up to which those out of the picture may stay.
    private(set) var bytes = 0
    private let limit: Int, files: TrafficModels.Files, clock: () -> Double

    init(
        limit: Int = 12 << 20,
        files: @escaping TrafficModels.Files = TrafficModels.bundled,
        clock: @escaping () -> Double = CACurrentMediaTime
    ) {
        (self.limit, self.files, self.clock) = (limit, files, clock)
        for name in [UIApplication.didReceiveMemoryWarningNotification, UIApplication.didEnterBackgroundNotification] {
            NotificationCenter.default
                .addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.keep(0) }
                }
        }
    }

    /// Whether the picture of a car (its number in `VehicleRoster`) is there; else it is on its way from now on, or as soon as it is its turn.
    func has(_ car: Int) -> Bool {
        guard let fleet = VehicleRoster.shared, fleet.cars.indices.contains(car) else { return false }
        let file = fleet.cars[car].file, now = clock()
        used[file] = now
        switch all[file] {
        case .there(let p, _): return p[car] != nil
        case .reading: return false
        // (what could not be read is asked for again after a while)
        case .broken(let at) where now - at < 30: return false
        default: break
        }
        guard reading < 2, let numbers = fleet.ofFile[file] else { return false }
        all[file] = .reading
        reading += 1
        Task {
            let p = await Self.read(file, numbers, files), size = p.values.reduce(0) { $0 + $1.bytesPerRow * $1.height }
            reading -= 1
            all[file] = p.isEmpty ? .broken(clock()) : .there(p, bytes: size)
            bytes += size
            if bytes > limit { keep(limit) }
        }
        return false
    }

    /// The car is in the picture, drawn from its own a while ago: what it was drawn from is not the first to go.
    func see(_ car: Int) {
        guard let fleet = VehicleRoster.shared, fleet.cars.indices.contains(car),
              case .there = all[fleet.cars[car].file] else { return }
        used[fleet.cars[car].file] = clock()
    }

    /// Whether it will be there soon: the map asks again in its next frame.
    func isComing(_ car: Int) -> Bool {
        guard let fleet = VehicleRoster.shared, fleet.cars.indices.contains(car) else { return false }
        return switch all[fleet.cars[car].file] { case nil, .reading: true; default: false }
    }

    func picture(_ car: Int) -> CGImage? {
        guard let fleet = VehicleRoster.shared, fleet.cars.indices.contains(car),
              case .there(let p, _) = all[fleet.cars[car].file] else { return nil }
        return p[car]
    }
    func width(_ car: Int) -> Double {
        VehicleRoster.shared?.cars[car].width ?? 2.8
    }

    /// Those not seen the longest go until so many bytes are left; those of the last picture stay.
    func keep(_ most: Int) {
        let last = (used.values.max() ?? 0) - 1
        for (file, at) in used.sorted(by: { $0.value < $1.value }) where bytes > most && at < last {
            guard case .there(_, let size) = all[file] else { continue }
            (all[file], used[file]) = (nil, nil)
            bytes -= size
        }
    }

    @concurrent private nonisolated static func read(
        _ file: String,
        _ numbers: [String: Int],
        _ files: TrafficModels.Files
    ) async -> [Int: CGImage] {
        guard let m = files(file).flatMap({ try? VehicleModel($0) }) else { return [:] }
        var out: [Int: CGImage] = [:]
        for (i, c) in m.head.cars.enumerated() {
            guard let n = numbers[c.name], let d = try? m.top(i), let s = CGImageSourceCreateWithData(d as CFData, nil),
                  let p = CGImageSourceCreateImageAtIndex(
                      s,
                      0,
                      nil
                  ),
                  let g = CGContext(
                      data: nil,
                      width: p.width,
                      height: p.height,
                      bitsPerComponent: 8,
                      bytesPerRow: 0,
                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
                  ) else { continue }
            // (unpacked here: else the main thread would do it while it draws, each time anew)
            g.draw(p, in: CGRect(x: 0, y: 0, width: p.width, height: p.height))
            out[n] = g.makeImage()
        }
        return out
    }
}
