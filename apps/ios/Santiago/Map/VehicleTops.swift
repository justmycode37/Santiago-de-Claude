import CoreGraphics
import Foundation
import ImageIO
import QuartzCore
import UIKit

/// The real vehicles from straight above, for the flat map, and from all sides, for a tilted one the world is not there for: small pictures out of their models' files, read and unpacked in the background when one is first seen, two files at a time.
/// `VehicleArt` keeps what it has drawn of them; so these are only needed when a size is drawn anew, and those not seen for a while go when they are too many.
final class VehicleTops {
    static let shared = VehicleTops()

    /// A car from its right and its left, its front to the right in both as it is painted, and its ends; from the rail to the roof. (Nil: that end is open, the next car is there.)
    struct Walls { var side: CGImage, left: CGImage, front: CGImage?, rear: CGImage? }
    struct Seen { var top: CGImage, walls: Walls? }
    /// What there is of a file, and what is still to come: while its walls are being read its roofs stay.
    private struct File {
        var cars: [Int: Seen] = [:], bytes = 0, isRead = false
        /// Since when something of it could not be read.
        var brokeAt: Double?
        func has(_ car: Int, _ walls: Bool) -> Bool {
            cars[car].map { !walls || $0.walls != nil } ?? false
        }
    }
    private var all: [String: File] = [:], used: [String: Double] = [:], reading = 0
    /// Seconds until what could not be read is asked for again.
    private static let again = 30.0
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
        has(car, walls: false)
    }
    /// - Parameter walls: those of its sides as well
    func has(_ car: Int, walls: Bool) -> Bool {
        guard let name = file(car) else { return false }
        let now = clock(), was = all[name] ?? File()
        used[name] = now
        if was.has(car, walls) { return true }
        guard !was.isRead, was.brokeAt.map({ now - $0 >= Self.again }) ?? true, reading < 2,
              let numbers = VehicleRoster.shared?.ofFile[name] else { return false }
        all[name, default: was].isRead = true
        reading += 1
        Task {
            let p = await Self.read(name, numbers, files, walls: walls)
            reading -= 1
            var f = all[name] ?? File()
            f.isRead = false
            if !p.isEmpty {
                bytes -= f.bytes
                (f.cars, f.bytes) = (p, p.values.reduce(0) { n, s in
                    [s.top, s.walls?.side, s.walls?.left, s.walls?.front, s.walls?.rear]
                        .reduce(n) { $0 + ($1.map { $0.bytesPerRow * $0.height } ?? 0) }
                })
                bytes += f.bytes
            }
            // (a file without a picture it should have is as good as one that cannot be read: not again in each frame)
            f.brokeAt = numbers.values.allSatisfy { f.has($0, walls) } ? nil : clock()
            all[name] = f
            if bytes > limit { keep(limit) }
        }
        return false
    }
    private func file(_ car: Int) -> String? {
        VehicleRoster.shared.flatMap { $0.cars.indices.contains(car) ? $0.cars[car].file : nil }
    }

    /// The car is in the picture, drawn from its own a while ago: what it was drawn from is not the first to go.
    func see(_ car: Int) {
        guard let name = file(car), all[name]?.cars.isEmpty == false else { return }
        used[name] = clock()
    }

    /// Whether it will be there soon, also while others are read first: the map asks again in its next frame.
    /// - Parameter walls: those of its sides as well
    func isComing(_ car: Int, walls: Bool = false) -> Bool {
        guard let name = file(car) else { return false }
        return all[name].map { $0.isRead || !$0.has(car, walls) && $0.brokeAt == nil } ?? true
    }

    func picture(_ car: Int) -> CGImage? {
        file(car).flatMap { all[$0]?.cars[car]?.top }
    }
    func walls(_ car: Int) -> Walls? {
        file(car).flatMap { all[$0]?.cars[car]?.walls }
    }
    func width(_ car: Int) -> Double {
        VehicleRoster.shared?.cars[car].width ?? 2.8
    }

    /// Those not seen the longest go until so many bytes are left; those of the last picture stay.
    func keep(_ most: Int) {
        let last = (used.values.max() ?? 0) - 1
        for (file, at) in used.sorted(by: { $0.value < $1.value }) where bytes > most && at < last {
            guard let f = all[file], !f.isRead, !f.cars.isEmpty else { continue }
            (all[file], used[file]) = (nil, nil)
            bytes -= f.bytes
        }
    }

    @concurrent private nonisolated static func read(
        _ file: String,
        _ numbers: [String: Int],
        _ files: TrafficModels.Files,
        walls: Bool
    ) async -> [Int: Seen] {
        guard let m = files(file).flatMap({ try? VehicleModel($0) }) else { return [:] }
        var out: [Int: Seen] = [:], pages: [Int: CGImage] = [:]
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
            guard let top = g.makeImage() else { continue }
            out[n] = Seen(top: top, walls: nil)
            guard walls else { continue }
            if pages[c.page] == nil { pages[c.page] = page(m, c.page) }
            guard let page = pages[c.page], let side = wall(page, c.faces.side, c, Self.sideLight) else { continue }
            out[n]?.walls = Walls(
                side: side,
                left: c.faces.left.flatMap { wall(page, $0, c, Self.sideLight) } ?? side,
                front: c.faces.front.flatMap { wall(page, $0, c, Self.endLight) },
                rear: c.faces.rear.flatMap { wall(page, $0, c, Self.endLight) }
            )
        }
        return out
    }

    /// How light the sides and the ends are beside the roof, as `VehicleArt` has them.
    nonisolated private static let sideLight = 0.9, endLight = 0.8
    /// Which of a page's levels: 512 pixels, for a car of 25 m about 20 a metre.
    nonisolated private static let level = 1

    /// A painted page. The system unpacks what the graphics chip reads (ASTC), once it has the head of such a file.
    nonisolated private static func page(_ m: VehicleModel, _ i: Int) -> CGImage? {
        guard let raw = try? m.page(i) else { return nil }
        let sizes = m.head.pages[i].levels, from = sizes[..<level].reduce(0, +),
            side = UInt32(VehicleModel.page >> level)
        func three(_ n: UInt32) -> [UInt8] {
            [UInt8(n & 255), UInt8(n >> 8 & 255), UInt8(n >> 16 & 255)]
        }
        let block = UInt8(VehicleModel.block)
        var file = Data([0x13, 0xAB, 0xA1, 0x5C, block, block, 1] + three(side) + three(side) + three(1))
        file.append(contentsOf: raw[from ..< from + sizes[level]])
        guard let s = CGImageSourceCreateWithData(file as CFData, nil) else { return nil }
        // (its alpha says what is glass, not what is see-through)
        return CGImageSourceCreateImageAtIndex(s, 0, nil).flatMap { p in
            p.dataProvider?.data.flatMap(CGDataProvider.init).flatMap { d in
                CGImage(
                    width: p.width,
                    height: p.height,
                    bitsPerComponent: p.bitsPerComponent,
                    bitsPerPixel: p.bitsPerPixel,
                    bytesPerRow: p.bytesPerRow,
                    space: p.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                    bitmapInfo: CGBitmapInfo(rawValue: p.bitmapInfo.rawValue & ~CGBitmapInfo.alphaInfoMask.rawValue
                        | CGImageAlphaInfo.noneSkipLast.rawValue),
                    provider: d,
                    decode: nil,
                    shouldInterpolate: true,
                    intent: .defaultIntent
                )
            }
        }
    }

    /// One face of a car out of its page, and under it what is dark there: the wheels.
    nonisolated private static func wall(
        _ page: CGImage,
        _ f: [Float],
        _ c: VehicleModel.Head.Car,
        _ light: Double
    ) -> CGImage? {
        let side = Double(page.width), r = CGRect(
            x: Double(f[0]) * side,
            y: Double(f[1]) * side,
            width: Double(f[2] - f[0]) * side,
            height: Double(f[3] - f[1]) * side
        ).insetBy(dx: 0.5, dy: 0.5).integral.intersection(CGRect(x: 0, y: 0, width: side, height: side))
        guard r.width >= 1, r.height >= 1, let face = page.cropping(to: r) else { return nil }
        let h = Double(face.height), all = (h * Double(c.height / (c.height - c.floor))).rounded(), whole = CGRect(
            x: 0,
            y: 0,
            width: Double(face.width),
            height: all
        )
        guard let g = CGContext(
            data: nil,
            width: face.width,
            height: Int(all),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        g.setFillColor(CGColor(srgbRed: 0.2, green: 0.21, blue: 0.22, alpha: 1))
        g.fill(whole)
        g.draw(face, in: CGRect(x: 0, y: all - h, width: whole.width, height: h))
        g.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1 - light))
        g.fill(whole)
        return g.makeImage()
    }
}
