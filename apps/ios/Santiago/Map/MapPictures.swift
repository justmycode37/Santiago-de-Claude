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
                let p = UIBezierPath(
                    roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75),
                    cornerRadius: 2
                )
                ground.setFill(); p.fill()
                UIColor(hex: 0x767676).setStroke(); p.lineWidth = 1; p.stroke()
            }
        }
        // The spot that marks a place: a disc, a ring, or for the larger towns a ring round a ring or round a disc.
        return UIGraphicsImageRenderer(size: CGSize(width: n + 2, height: n + 2)).image { r in
            for d in NameSign.discs(String(name)) ?? [(n, true)] { MapDraw.disc(
                r.cgContext,
                CGPoint(x: n / 2 + 1, y: n / 2 + 1),
                d.size / 2,
                d.isLine ? UIColor(hex: 0xBDBDBD) : ground
            ) }
        }
    }
}
