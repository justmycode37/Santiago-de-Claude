import Accelerate
import CoreGraphics
import Foundation

/// A photo made ready for its place, all of it in one picture: the shade under its words, the one under the clock, and the soft end, where it
/// grows out of focus and goes over into the page. Made once beside the main thread; on the page it is a picture like any other, and
/// costs nothing while it moves.
nonisolated struct PhotoFinish: Equatable, Sendable {
    /// A shade that is whole from one edge of the place to `full` points from it, and gone `soft` points further.
    struct Shade: Equatable, Sendable {
        var colour = PhotoShade.none
        var full: CGFloat = 0, soft: CGFloat = 0
        var isFromTop = true

        /// How much of it there is at `y` of a place that is `height` high.
        func share(at y: CGFloat, of height: CGFloat) -> Double {
            let from = isFromTop ? y : height - y
            return 1 - Self.eased(Double((from - full) / max(1, soft)))
        }

        /// 0…1 without a corner at either end.
        static func eased(_ t: Double) -> Double {
            let t = min(1, max(0, t)); return t * t * t *
                (t * (t * 6 - 15) + 10)
        }
    }

    /// The last points of it, in which it turns into the page: out of focus first, then lighter and lighter in a haze of its own colour, and
    /// that goes over into white. (White straight over dark trees would be a grey band.) Into a dark page it sinks without all that.
    struct End: Equatable, Sendable {
        var length: CGFloat
        /// sRGB, 0…1.
        var page: PhotoGround.Pixel
        /// Not with Reduce Transparency: there it only goes over.
        var isBlurred = true
        /// The haze has this hue.
        var hue = 0.58

        /// The most it is out of focus, in points; and how many times the light grows by the end.
        static let blur = 34.0, light = 8.0

        private var isLight: Bool { PhotoShade.luminance(page.red, page.green, page.blue) > 0.5 }
        private func depth(_ y: CGFloat,
                           _ height: CGFloat) -> Double
        {
            Double((y - (height - length)) / max(1, length))
        }
        private static func soft(_ t: Double) -> Double {
            let t = min(1, max(0, t)); return t * t * (3 - 2 * t)
        }

        /// How much of what is seen at `y` is haze or page, no longer photo.
        func share(at y: CGFloat, of height: CGFloat) -> Double {
            Self.soft((depth(y, height) + 0.02) / 0.98)
        }

        /// The colour it goes into there.
        func colour(at y: CGFloat, of height: CGFloat) -> PhotoGround.Pixel {
            guard isLight else { return page }
            let t = Self.soft((depth(y, height) - 0.15) / 0.8), haze = PhotoGround.Pixel(
                hue: hue,
                saturation: 0.16 + 0.34 * PhotoShade.blueness(hue),
                value: 0.93
            )
            return PhotoGround.Pixel(
                red: haze.red + (page.red - haze.red) * t,
                green: haze.green + (page.green - haze.green) * t,
                blue: haze.blue + (page.blue - haze.blue) * t
            )
        }

        /// So many times its light the photo has there.
        func gain(at y: CGFloat, of height: CGFloat) -> Double {
            isLight ? pow(
                Self.light,
                Self.soft((depth(y, height) + 0.04) / 1.04)
            ) : 1
        }

        /// How far out of focus, in points; from a little further up than it goes.
        func blur(at y: CGFloat, of height: CGFloat) -> Double {
            let t = min(1, max(0, Double((y - (height - length * 1.4)) / max(1, length * 1.15))))
            return isBlurred ? Self.blur * pow(t, 1.5) : 0
        }
    }

    var shades: [Shade] = []
    var end: End?

    // MARK: What it needs

    /// For a photo cut to its place, `words` points high at one edge and `clock` at the top. The shade under words lies on to the edge they
    /// stand at; they themselves end where the photo begins to go.
    static func of(
        _ ground: PhotoGround,
        image: CGSize,
        in place: CGSize,
        words: CGFloat,
        isFromTop: Bool,
        clock: CGFloat,
        contrast: Double,
        end: End?
    ) -> PhotoFinish {
        func pixels(_ from: CGFloat, _ to: CGFloat) -> [PhotoGround.Pixel] {
            ground.pixels(in: PhotoCrop.part(
                of: image,
                focus: CGPoint(x: 0.5, y: 0.5),
                in: place,
                under: CGRect(x: 0, y: from, width: place.width, height: to - from)
            ))
        }
        // (in the colour of that very part: under a mountain meadow's green a white sky would be poison)
        func needed(_ from: CGFloat, _ to: CGFloat, _ contrast: Double) -> PhotoShade {
            guard to > from else { return .none }
            let there = pixels(from, to)
            return PhotoShade.needed(there, hue: PhotoGround.hue(there), contrast: contrast)
        }
        let h = place.height, words = min(words, h), last = h - (end?.length ?? 0)
        var shades: [Shade] = []
        let under = isFromTop ? needed(0, words, contrast) : needed(h - words, last, contrast)
        if under != .none { shades.append(Shade(
            colour: under,
            full: words,
            soft: h * (isFromTop ? 0.45 : 0.28),
            isFromTop: isFromTop
        )) }
        let above = needed(0, clock, PhotoShade.signs)
        if above != .none { shades.append(Shade(colour: above, full: clock * 0.8, soft: clock * 2.8)) }
        var end = end
        if let e = end { end?.hue = PhotoGround.hue(pixels(h - e.length, h)) }
        return PhotoFinish(shades: shades, end: end)
    }

    // MARK: Making it

    /// The levels of the blur, in points; a row takes from the two beside its own.
    private static let levels: [Double] = [0, 2, 6, 15, End.blur]

    /// `image` as it fills `place` (points), with all of this in it. nil: no memory for it.
    func made(of image: CGImage, in place: CGSize) -> CGImage? {
        guard place.width > 0, place.height > 0 else { return nil }
        let w = image.width, h = image.height, lies = PhotoCrop.frame(
            of: CGSize(width: w, height: h),
            focus: CGPoint(x: 0.5, y: 0.5),
            in: place
        ), scale = CGFloat(h) / max(1, lies.height)
        guard w > 0, h > 0, let c = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ), let data = c.data else { return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let bytes = data.assumingMemoryBound(to: UInt8.self), row = c.bytesPerRow
        func y(_ i: Int) -> CGFloat {
            (CGFloat(i) + 0.5) / scale + lies.minY
        }

        // The part that is out of focus, once at each level. (Before the shades: a blurred shade would reach up into the words.)
        let first = end.map { e in (0 ..< h).first { e.blur(at: y($0), of: place.height) > 0 || e.share(
            at: y($0),
            of: place.height
        ) > 0 } ?? h } ?? h
        var soft: [vImage_Buffer] = []
        defer { soft.forEach { free($0.data) } }
        if end?.isBlurred == true, first < h {
            var source = vImage_Buffer(
                data: data,
                height: vImagePixelCount(h),
                width: vImagePixelCount(w),
                rowBytes: row
            )
            for level in Self.levels {
                var out = vImage_Buffer()
                guard vImageBuffer_Init(
                    &out,
                    vImagePixelCount(h - first),
                    vImagePixelCount(w),
                    32,
                    vImage_Flags(kvImageNoFlags)
                ) == kvImageNoError else { return nil }
                soft.append(out)
                // (a tent this wide is a bell of that spread)
                let size = UInt32(max(1, Int(level * scale * 2.45) * 2 + 1))
                guard vImageTentConvolve_ARGB8888(
                    &source,
                    &out,
                    nil,
                    0,
                    vImagePixelCount(first),
                    size,
                    size,
                    nil,
                    vImage_Flags(kvImageEdgeExtend)
                ) == kvImageNoError else { return nil }
            }
        }

        let n = vDSP_Length(w)
        // (a little noise in the rounding: a slow change of one colour would show its steps)
        let noise: [Float] = (0 ..< w + 997).map { _ in Float.random(in: -0.5 ..< 0.5) }
        var a = [Float](repeating: 0, count: w), b = a, out = a, table = [Float](repeating: 0, count: 257)
        for i in 0 ..< h {
            let at = y(i), gone = end?.share(at: at, of: place.height) ?? 0, blur = i < first ? 0 : end?.blur(
                at: at,
                of: place.height
            ) ?? 0
            let into = end?.colour(at: at, of: place.height), gain = end?.gain(at: at, of: place.height) ?? 1
            let shares = shades.map { $0.share(at: at, of: place.height) }
            if gone == 0, blur == 0, !shares.contains(where: { $0 > 0 }) { continue }
            let upper = Self.levels.firstIndex { $0 >= blur } ?? Self.levels.count - 1, under = max(0, upper - 1)
            var mix = upper == 0 ? 0 : Float((blur - Self.levels[under]) / (Self.levels[upper] - Self.levels[under]))
            for channel in 0 ..< 3 {
                var by = 1.0
                for (s, share) in zip(shades, shares) {
                    let part = channel == 0 ? s.colour.blue : channel == 1 ? s.colour.green : s.colour.red
                    by *= 1 - (1 - part) * share
                }
                let isPlain = gone == 0 && gain == 1,
                    page = into.map { channel == 0 ? $0.blue : channel == 1 ? $0.green : $0.red } ?? 0
                if !isPlain {
                    Self.fill(&table, by: by, gain: gain, page: page, gone: gone)
                }
                let target = bytes + i * row + channel
                if blur > 0, !soft.isEmpty {
                    func line(_ level: Int)
                        -> UnsafePointer<UInt8>
                    {
                        UnsafePointer(soft[level].data.assumingMemoryBound(to: UInt8.self) + (i - first) * soft[level]
                            .rowBytes + channel)
                    }
                    vDSP_vfltu8(line(under), 4, &a, 1, n)
                    vDSP_vfltu8(line(upper), 4, &b, 1, n)
                    vDSP_vintb(a, 1, b, 1, &mix, &a, 1, n)
                } else { vDSP_vfltu8(target, 4, &a, 1, n) }
                if isPlain { var by = Float(by); vDSP_vsmul(a, 1, &by, &out, 1, n) } else { vDSP_vlint(
                    table,
                    a,
                    1,
                    &out,
                    1,
                    n,
                    256
                ) }
                noise.withUnsafeBufferPointer { vDSP_vadd(
                    out,
                    1,
                    $0.baseAddress! + (i * 331 + channel * 97) % 997,
                    1,
                    &out,
                    1,
                    n
                ) }
                var low: Float = 0, high: Float = 255
                vDSP_vclip(out, 1, &low, &high, &out, 1, n)
                vDSP_vfixru8(out, 1, target, 4, n)
            }
        }
        return c.makeImage()
    }

    private static let light: [Double] = (0 ..< 256).map { PhotoShade.linear(Double($0) / 255) }

    /// What becomes of each of the 256 numbers a channel can have. One more stands behind them: between two of them `vDSP_vlint` reads the next one too, and
    /// for white (255) that is the 257th.
    static func fill(_ table: inout [Float], by: Double, gain: Double, page: Double, gone: Double) {
        for v in 0 ..< 256 {
            let k = Double(v) * by, l = Int(k), next = light[min(255, l + 1)]
            let lit = light[l] + (next - light[l]) * (k - Double(l))
            // (more light, and never more than white)
            let seen = shown(1 - pow(1 - lit, gain))
            table[v] = Float((seen * (1 - gone) + page * gone) * 255)
        }
        table[256] = table[255]
    }

    /// Light as a number of the screen.
    private static func shown(_ v: Double) -> Double {
        v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055
    }
}
