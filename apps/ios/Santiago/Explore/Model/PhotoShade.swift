import CoreGraphics
import Foundation
import ImageIO

/// The shade under white words on a photo: the photo multiplied by a deep colour of its own, blue over snow, green over a lake, so that it
/// goes on to its edge with all it shows. Only as deep as the words need on this very photo.
nonisolated struct PhotoShade: Equatable, Sendable {
    /// What the photo is multiplied by, 0…1 each; white: nothing.
    var red = 1.0, green = 1.0, blue = 1.0

    static let none = PhotoShade()

    /// White words have to have this much contrast (WCAG AA), and with Increase Contrast that (AAA).
    static let words = 4.5, strong = 7.0
    /// The clock and the signs beside it, large and bold.
    static let signs = 3.0
    /// The brightest specks left out, and a little more than asked for: the few pixels it is worked out on are means, and a lit wall has
    /// lighter stones than its mean.
    static let share = 0.99, margin = 1.06

    // MARK: Light

    static func linear(_ v: Double) -> Double {
        v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
    }
    static func luminance(_ r: Double, _ g: Double,
                          _ b: Double) -> Double
    {
        0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
    /// White on that.
    static func contrast(_ luminance: Double) -> Double {
        1.05 / (luminance + 0.05)
    }

    /// `linear` in steps, for thousands of pixels again and again.
    private static let lights = (0 ..< 4096).map { linear(Double($0) / 4095) }

    // MARK: How deep

    /// The colour goes from none over a clear one to a dark one of this hue, `t` 0…1.
    static func step(_ t: Double, hue: Double) -> PhotoShade {
        // (blue as a sky or a shadow on snow is; anything else as strong as that looks like a filter)
        let most = 0.14 + 0.62 * blueness(hue), p = PhotoGround.Pixel(
            hue: hue,
            saturation: min(most, t * 1.7),
            value: 1 - 0.86 * t
        )
        return PhotoShade(red: p.red, green: p.green, blue: p.blue)
    }

    /// 1 for the blue of a clear sky, near nothing from green round to violet.
    static func blueness(_ hue: Double) -> Double {
        pow(max(0, cos((hue - 0.58) * 2 * .pi)), 5)
    }

    /// The least that gives white its contrast on all of `ground`.
    static func needed(_ ground: some Collection<PhotoGround.Pixel>, hue: Double,
                       contrast: Double = words) -> PhotoShade
    {
        guard !ground.isEmpty else { return none }
        // (so light may a pixel be, and so many may be lighter)
        let most = 1.05 / (contrast * margin) - 0.05, specks = ground.count - 1 - min(
            ground.count - 1,
            Int(Double(ground.count) * share)
        )
        func holds(_ s: PhotoShade) -> Bool {
            func light(_ v: Double) -> Double {
                lights[Int(min(1, max(0, v)) * 4095 + 0.5)]
            }
            var over = 0
            for p in ground
                where 0.2126 * light(p.red * s.red) + 0.7152 * light(p.green * s.green) + 0.0722 *
                light(p.blue * s.blue) > most
            {
                over += 1
                if over > specks { return false }
            }
            return true
        }
        if holds(none) { return none }
        var low = 0.0, high = 1.0
        for _ in 0 ..< 9 {
            let mid = (low + high) / 2
            if holds(step(mid, hue: hue)) { high = mid } else { low = mid }
        }
        return step(high, hue: hue)
    }
}

/// A photo in few pixels: how light it is where words come to stand, and its hue.
nonisolated struct PhotoGround: Equatable, Sendable {
    struct Pixel: Equatable, Sendable { var red: Double, green: Double, blue: Double }

    var width: Int, height: Int
    var pixels: [Pixel]
    /// 0…1, the one there is most of.
    var hue: Double

    init(width: Int, height: Int, pixels: [Pixel]) {
        (self.width, self.height, self.pixels) = (width, height, pixels)
        hue = Self.hue(pixels)
    }

    /// Pixels of its longer side as the page uses it: fine enough for the lamps of a Ferris wheel under a tile's name.
    static let shown = 192

    init?(_ image: CGImage, side: Int = shown) {
        let f = Double(side) / Double(max(image.width, image.height, 1)), w = max(1, Int(Double(image.width) * f)),
            h = max(
                1,
                Int(Double(image.height) * f)
            )
        var bytes = [UInt8](repeating: 0, count: w * h * 4)
        let ok = bytes.withUnsafeMutableBytes { p in
            guard let c = CGContext(
                data: p.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { return false }
            c.interpolationQuality = .medium
            c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        self.init(
            width: w,
            height: h,
            pixels: (0 ..< w * h).map { Pixel(
                red: Double(bytes[$0 * 4]) / 255,
                green: Double(bytes[$0 * 4 + 1]) / 255,
                blue: Double(bytes[$0 * 4 + 2]) / 255
            ) }
        )
    }

    /// The pixels of a part of it, 0…1 from the upper left.
    func pixels(in part: CGRect) -> [Pixel] {
        guard width > 0, height > 0, part.minX.isFinite, part.minY.isFinite, part.maxX.isFinite,
              part.maxY.isFinite else { return [] }
        let x0 = max(0, min(width - 1, Int(part.minX * Double(width)))), x1 = max(
            x0 + 1,
            min(width, Int((part.maxX * Double(width)).rounded(.up)))
        )
        let y0 = max(0, min(height - 1, Int(part.minY * Double(height)))), y1 = max(
            y0 + 1,
            min(height, Int((part.maxY * Double(height)).rounded(.up)))
        )
        return (y0 ..< y1).flatMap { pixels[($0 * width + x0) ..< ($0 * width + x1)] }
    }

    /// The mean of the hues, each by how much colour it has; without any, the blue of a shadow. (A grey sky often leans to violet: as a
    /// shade that would be a colour nobody sees in the photo.)
    static func hue(_ pixels: [Pixel]) -> Double {
        var x = 0.0, y = 0.0, sum = 0.0
        for p in pixels {
            let most = max(p.red, p.green, p.blue), c = most - min(p.red, p.green, p.blue)
            guard c > 0.02 else { continue }
            let h = (most == p.red ? (p.green - p.blue) / c : most == p
                .green ? 2 + (p.blue - p.red) / c : 4 + (p.red - p.green) / c) / 6 * 2 * .pi
            (x, y, sum) = (x + cos(h) * c, y + sin(h) * c, sum + c)
        }
        guard sum > 0.02 * Double(max(1, pixels.count)), hypot(x, y) > 0.1 * sum else { return 0.58 }
        let h = atan2(y, x) / (2 * .pi)
        let hue = h < 0 ? h + 1 : h
        return (0.585 ... 0.86).contains(hue) ? 0.58 : hue
    }
}

nonisolated extension ExplorePhoto {
    /// Its tone in numbers.
    var pixel: PhotoGround.Pixel {
        let v = Int(tone.dropFirst(), radix: 16) ?? 0x6B7780
        return PhotoGround.Pixel(
            red: Double(v >> 16 & 255) / 255,
            green: Double(v >> 8 & 255) / 255,
            blue: Double(v & 255) / 255
        )
    }
}

/// Which part of a photo fills a place, with its focus in sight.
nonisolated enum PhotoCrop {
    /// Where the whole photo lies in the place's own points.
    /// - Parameter height: how far down the focus comes to lie, 0…1, where the photo allows
    static func frame(of image: CGSize, focus: CGPoint, in place: CGSize, height: CGFloat = 0.5) -> CGRect {
        guard image.width > 0, image.height > 0, place.width > 0, place.height > 0 else { return CGRect(
            origin: .zero,
            size: place
        ) }
        let scale = max(place.width / image.width, place.height / image.height), size = CGSize(
            width: image.width * scale,
            height: image.height * scale
        )
        func at(_ whole: CGFloat, _ part: CGFloat, _ focus: CGFloat, _ to: CGFloat) -> CGFloat {
            min(
                0,
                max(part - whole, part * to - whole * focus)
            )
        }
        return CGRect(
            origin: CGPoint(x: at(size.width, place.width, focus.x, 0.5), y: at(
                size.height,
                place.height,
                focus.y,
                height
            )),
            size: size
        )
    }

    /// The part of the photo, 0…1, that lies under `area` of the place.
    static func part(of image: CGSize, focus: CGPoint, in place: CGSize, under area: CGRect) -> CGRect {
        let f = frame(of: image, focus: focus, in: place)
        guard f.width > 0, f.height > 0 else { return CGRect(x: 0, y: 0, width: 1, height: 1) }
        return CGRect(
            x: (area.minX - f.minX) / f.width,
            y: (area.minY - f.minY) / f.height,
            width: area.width / f.width,
            height: area.height / f.height
        )
    }

    /// The longer side in pixels it has to be decoded at to be sharp there.
    static func pixels(of image: CGSize, in place: CGSize, scale: CGFloat) -> Int {
        let f = frame(of: image, focus: CGPoint(x: 0.5, y: 0.5), in: place)
        return Int((max(f.width, f.height) * scale).rounded(.up))
    }

    /// So many pixels a photo may have (`PictureSize`): fewer than elsewhere, as the page has many of them.
    static let most = 40_000_000

    static func canBeMade(_ source: CGImageSource) -> Bool {
        size(source) != nil
    }

    /// Upright, in pixels, as the file says; nil where that is none or too much.
    private static func size(_ source: CGImageSource) -> CGSize? {
        guard let (w, h) = PictureSize.stated(source),
              PictureSize.isSane(width: w, height: h, most: most) else { return nil }
        let turned =
            (CGImageSourceCopyPropertiesAtIndex(source, 0,
                                                nil) as? [CFString: Any])?[kCGImagePropertyOrientation] as? Int ?? 1
        return turned > 4 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    /// The part that fills a place of so many pixels, and no more of the photo: a wide one behind a tall card would take three times the
    /// memory. Smaller where the photo has less.
    static func cut(_ source: CGImageSource, focus: CGPoint, to place: CGSize, height: CGFloat = 0.5) -> CGImage? {
        guard place.width >= 1, place.height >= 1, place.width.isFinite, place.height.isFinite,
              let size = size(source) else { return nil }
        let asked = pixels(of: size, in: place, scale: 1), side = min(asked, Int(max(size.width, size.height)))
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary) else { return nil }
        let f = CGFloat(side) / CGFloat(asked), out = CGSize(
            width: max(1, (place.width * f).rounded()),
            height: max(1, (place.height * f).rounded())
        )
        guard let c = CGContext(
            data: nil,
            width: Int(out.width),
            height: Int(out.height),
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }
        let r = frame(of: CGSize(width: image.width, height: image.height), focus: focus, in: out, height: height)
        c.interpolationQuality = .high
        c.draw(image, in: CGRect(x: r.minX, y: out.height - r.maxY, width: r.width, height: r.height))
        return c.makeImage()
    }
}

nonisolated extension PhotoGround.Pixel {
    init(hue: Double, saturation s: Double, value v: Double) {
        let h = (hue - hue.rounded(.down)) * 6
        func part(_ n: Double) -> Double {
            let k = (n + h).truncatingRemainder(dividingBy: 6)
            return v - v * s * max(0, min(k, 4 - k, 1))
        }
        self.init(red: part(5), green: part(3), blue: part(1))
    }
}
