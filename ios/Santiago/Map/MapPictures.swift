import UIKit

/// Pictures the style asks for by names that are not swisstopo's: the room of our own names (`NameRoom`), and for the dark map the
/// rings of the towns and the signs of the roads, light lines on dark ground (swisstopo's are white all over).
enum MapPictures {
    static func image(_ name: String) -> UIImage? {
        NameRoom.image(name) ?? (name.hasPrefix("dark|") ? dark(name.dropFirst(5)) : nil)
    }

    private static func dark(_ name: Substring) -> UIImage? {
        guard let n = name.split(separator: "_").last.flatMap({ Double($0) }) else { return nil }
        let ground = UIColor(hex: 0x151515)
        // (the number of a road's sign is how many letters it holds)
        if name.hasPrefix("box") {
            let size = CGSize(width: 6 + 6 * n, height: 15)
            return UIGraphicsImageRenderer(size: size).image { _ in
                let p = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75), cornerRadius: 2)
                ground.setFill(); p.fill()
                UIColor(hex: 0x767676).setStroke(); p.lineWidth = 1; p.stroke()
            }
        }
        return UIGraphicsImageRenderer(size: CGSize(width: n + 2, height: n + 2)).image { r in spot(name, r.cgContext, CGPoint(x: n / 2 + 1, y: n / 2 + 1), n, UIColor(hex: 0xBDBDBD), ground) }
    }

    /// The spot that marks a place: a disc, a ring, or for the larger towns a ring round a ring or round a disc.
    private static func spot(_ name: Substring, _ g: CGContext, _ c: CGPoint, _ n: Double, _ line: UIColor, _ ground: UIColor) {
        func disc(_ d: Double, _ color: UIColor) { MapDraw.disc(g, c, d / 2, color) }
        disc(n, line)
        guard name.contains("circle") else { return }
        disc(n - 2.5, ground)
        if name.hasPrefix("circle_circle") { disc(n - 5, line); disc(n - 7.5, ground) } else if name.hasPrefix("dot_circle") { disc(n - 5.5, line) }
    }

    /// The same as a marker's icon, by swisstopo's name for it ("circle_dark_grey_8"); nil: it is a sign of another kind.
    static func spot(_ name: String, line: UIColor) -> MapIcon? {
        let plain = name.hasPrefix("dark|") ? name.dropFirst(5) : name[...]
        guard plain.hasPrefix("dot_") || plain.hasPrefix("circle_"), let n = plain.split(separator: "_").last.flatMap({ Double($0) }) else { return nil }
        return MapIcon(key: "spot|\(name)", size: CGSize(width: n, height: n), bleed: 1) { g, r, theme in
            // (on the pictures from above the letters are white, the rings black on white)
            spot(plain, g, CGPoint(x: r.midX, y: r.midY), n, plain.contains("black") ? UIColor(hex: 0x303030) : line, theme.dark && !theme.satellite ? UIColor(hex: 0x151515) : .white)
        }
    }
}
