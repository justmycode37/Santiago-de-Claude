// LOGIC_TEST
import CoreGraphics
import CoreLocation
import CoreText
import Foundation
import simd
@testable import Santiago

/// A few vehicles that go to and fro on straight ways, for the tests and for looking at them.
@MainActor final class TownVehicles: WorldVehicles {
    struct Way { var id: String, line: String, to: String, colour: UInt32, a: CLLocationCoordinate2D, b: CLLocationCoordinate2D, speed: Double, cars: [Double], width = 2.65, height = 3.6, isUnder = false
        /// It stands on this track, in the middle of it.
        var track: [CLLocationCoordinate2D] = []
    }
    var ways: [Way], isOn = true, alpha = 1.0, chosen = ""
    private(set) var asked = 0
    /// Now, for a vehicle that is at `a` then.
    var start = 0.0

    init(_ ways: [Way]) { self.ways = ways }

    func strength(at zoom: Double) -> Double { alpha }
    func vehicles(at time: Double, round: CLLocationCoordinate2D, reach: Double, isNear: Bool, hasSigns: Bool) async -> [WorldVehicle] {
        asked += 1
        return ways.map { w in
            let f = LocalFrame(w.a), end = f.metres(w.b), long = (end.x * end.x + end.y * end.y).squareRoot(), dir = end / max(long, 1), at = max(0, time - start) * w.speed
            var v = WorldVehicle(id: w.id, place: f.place(dir * at))
            var x = at + w.cars.reduce(0, +) / 2
            if isNear { for l in w.cars.reversed() { v.cars.insert(.init(rear: f.place(dir * (x - l + 0.4)), front: f.place(dir * x), isUnder: w.isUnder), at: 0); x -= l } }
            if isNear, !w.track.isEmpty { v.cars = Self.cars(w.cars, on: w.track) }
            (v.width, v.height, v.cabAtRear, v.colour, v.darkColour, v.speed) = (w.width, w.height, w.cars.count > 2, w.colour, w.colour, w.speed)
            (v.steepest, v.onRails) = w.cars.count > 2 ? (0.04, true) : (0.12, false)
            (v.dot, v.badge, v.sign, v.isChosen) = ("dot \(w.colour)", "badge \(w.colour) \(w.line)", hasSigns ? "sign \(w.to)" : "", w.id == chosen)
            return v
        }
    }
    private static func cars(_ long: [Double], on track: [CLLocationCoordinate2D]) -> [WorldVehicle.Car] {
        let f = LocalFrame(track[0]), p = track.map(f.metres), d = p.indices.dropFirst().reduce(into: [0.0]) { $0.append($0.last! + simd_distance(p[$1], p[$1 - 1])) }
        func at(_ x: Double) -> CLLocationCoordinate2D {
            let i = min(max(1, d.firstIndex { $0 >= x } ?? p.count - 1), p.count - 1)
            return f.place(p[i - 1] + (p[i] - p[i - 1]) * (x - d[i - 1]) / max(d[i] - d[i - 1], 0.01))
        }
        var x = (d.last! - long.reduce(0, +)) / 2
        return long.map { l in defer { x += l }; return .init(rear: at(x + 0.2), front: at(x + l - 0.2)) }
    }
    func picture(_ name: String, dark: Bool) -> (image: CGImage, size: CGSize)? {
        let p = name.split(separator: " ", maxSplits: 2).map(String.init), words = p[0] == "badge" ? p[2] : p[0] == "sign" ? name.dropFirst(5).description : ""
        let hex = p[0] == "sign" ? 0xffffff : UInt32(p[1]) ?? 0, ink: CGFloat = p[0] == "sign" ? 0.1 : 1
        let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, 11, nil)!
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: words, attributes: [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): CGColor(gray: ink, alpha: 1)]))
        let size = words.isEmpty ? CGSize(width: 12, height: 12) : CGSize(width: ceil(CTLineGetTypographicBounds(line, nil, nil, nil)) + 10, height: 18)
        guard let c = CGContext(data: nil, width: Int(size.width) * 3, height: Int(size.height) * 3, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        c.scaleBy(x: 3, y: 3)
        c.setFillColor(CGColor(srgbRed: CGFloat(hex >> 16 & 255) / 255, green: CGFloat(hex >> 8 & 255) / 255, blue: CGFloat(hex & 255) / 255, alpha: 1))
        c.setStrokeColor(CGColor(gray: 1, alpha: 1))
        let r = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1), path = CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil)
        c.addPath(path); c.fillPath(); c.addPath(path); c.strokePath()
        c.textPosition = CGPoint(x: 5, y: 5)
        CTLineDraw(line, c)
        return c.makeImage().map { ($0, size) }
    }

    /// Round Bern's station.
    static var bern: [Way] {
        func p(_ a: Double, _ b: Double) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: a, longitude: b) }
        return [Way(id: "ic", line: "IC 1", to: "Genève-Aéroport", colour: 0xEB0000, a: p(46.94935, 7.4372), b: p(46.9478, 7.4290), speed: 14, cars: Array(repeating: 25, count: 8), width: 2.9, height: 4.3),
                Way(id: "s", line: "S 3", to: "Belp", colour: 0x176B87, a: p(46.9500, 7.4405), b: p(46.9530, 7.4432), speed: 9, cars: Array(repeating: 24, count: 4), width: 2.9, height: 4.3),
                Way(id: "t9", line: "9", to: "Wabern", colour: 0x7B4B9A, a: p(46.94795, 7.4418), b: p(46.94805, 7.4455), speed: 5, cars: [8, 8, 8, 8, 8], width: 2.3),
                Way(id: "t7", line: "7", to: "Ostring", colour: 0xE98300, a: p(46.94765, 7.4386), b: p(46.9470, 7.4350), speed: 7, cars: [8, 8, 8, 8, 8], width: 2.3),
                Way(id: "b12", line: "12", to: "Länggasse", colour: 0x0B7A3B, a: p(46.9485, 7.4400), b: p(46.9500, 7.4370), speed: 6, cars: [10, 8], width: 2.55, height: 3.2)]
    }
}
