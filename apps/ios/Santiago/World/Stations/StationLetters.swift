import CoreGraphics
import CoreText
import Foundation
import Metal

/// The letters of the stations' signs in one picture, drawn once as the world is built.
nonisolated struct StationLetters {
    let letters: [Character: StationLetter]
    private let pixels: [UInt8]
    private static let cell = 64, columns = 16, rows = 12

    static let all =
        Array(
            "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 .,-–'’()/&+:ÄÖÜäöüßÀÂÇÈÉÊËÎÏÔÙÛàâçèéêëìîïòôùûœáíóúñŒ"
        )

    init?() {
        let w = Self.cell * Self.columns, h = Self.cell * Self.rows
        var pixels = [UInt8](repeating: 0, count: w * h), letters: [Character: StationLetter] = [:]
        let ok = pixels.withUnsafeMutableBytes { raw -> Bool in
            guard let g = CGContext(
                data: raw.baseAddress,
                width: w,
                height: h,
                bitsPerComponent: 8,
                bytesPerRow: w,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            // The cell is 1.5 times the letter's height each way: the foot at 0.62, a quarter free on the left.
            let one = CGFloat(Self.cell) / 1.5, font = CTFontCreateWithName("Helvetica-Bold" as CFString, one, nil)
            g.setFillColor(gray: 1, alpha: 1)
            for (i, c) in Self.all.enumerated() {
                let x = CGFloat(i % Self.columns * Self.cell), y = CGFloat(h - (i / Self.columns + 1) * Self.cell),
                    units = Array(String(c).utf16)
                var glyphs = [CGGlyph](repeating: 0, count: units.count)
                guard CTFontGetGlyphsForCharacters(font, units, &glyphs, units.count) else { continue }
                var advance = CGSize(), at = CGPoint(x: x + one * 0.25, y: y + one * 0.26)
                CTFontGetAdvancesForGlyphs(font, .horizontal, glyphs, &advance, 1)
                g.saveGState()
                g.clip(to: CGRect(x: x + 1, y: y + 1, width: CGFloat(Self.cell - 2), height: CGFloat(Self.cell - 2)))
                CTFontDrawGlyphs(font, glyphs, &at, 1, g)
                g.restoreGState()
                let u = Float(i % Self.columns) / Float(Self.columns), v = Float(i / Self.columns) / Float(Self.rows)
                letters[c] = StationLetter(
                    u0: u,
                    v0: v,
                    u1: u + 1 / Float(Self.columns),
                    v1: v + 1 / Float(Self.rows),
                    advance: Float(advance.width / one)
                )
            }
            return true
        }
        guard ok else { return nil }
        (self.pixels, self.letters) = (pixels, letters)
    }

    /// With smaller ones for afar, each the mean of four pixels.
    func texture(_ device: any MTLDevice) -> (any MTLTexture)? {
        var (w, h, from) = (Self.cell * Self.columns, Self.cell * Self.rows, pixels)
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: w, height: h, mipmapped: true)
        d.mipmapLevelCount = 5
        guard let t = device.makeTexture(descriptor: d) else { return nil }
        for level in 0 ..< 5 {
            from.withUnsafeBytes { t.replace(
                region: MTLRegionMake2D(0, 0, w, h),
                mipmapLevel: level,
                withBytes: $0.baseAddress!,
                bytesPerRow: w
            ) }
            var next = [UInt8](repeating: 0, count: w / 2 * (h / 2))
            for y in 0 ..< h / 2 {
                for x in 0 ..< w / 2 {
                    let a = 2 * y * w + 2 * x, b = a + w,
                        sum = Int(from[a]) + Int(from[a + 1]) + Int(from[b]) + Int(from[b + 1])
                    next[y * (w / 2) + x] = UInt8((sum + 2) / 4)
                }
            }
            (w, h, from) = (w / 2, h / 2, next)
        }
        return t
    }
}

/// The same for all that is drawn with them: the stations and the stops have one picture between them, made by whoever is built first.
final class StationAlphabet {
    private(set) var letters: [Character: StationLetter] = [:], picture: (any MTLTexture)?
    /// How often it was made, for the tests.
    private(set) var made = 0
    private var making: Task<Void, Never>?

    func make(_ device: any MTLDevice) async {
        if let making { return await making.value }
        let task = Task {
            made += 1
            guard let l = await Self.draw() else { return }
            picture = await Self.picture(l, device)
            letters = l.letters
        }
        making = task
        await task.value
    }
    @concurrent nonisolated private static func draw() async -> StationLetters? {
        StationLetters()
    }
    @concurrent nonisolated private static func picture(_ l: StationLetters,
                                                        _ device: any MTLDevice) async -> sending (any MTLTexture)?
    {
        l.texture(
            device
        )
    }
}
