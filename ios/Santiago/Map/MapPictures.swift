import UIKit

/// Pictures the style asks for by names that are not swisstopo's: the room of our own names (`NameRoom`), and for the dark map the
/// rings of the towns and the signs of the roads, light lines on dark ground (swisstopo's are white all over).
enum MapPictures {
    static func image(_ name: String) -> UIImage? {
        NameRoom.image(name) ?? (name.hasPrefix("dark|") ? dark(name.dropFirst(5)) : nil)
    }

    private static func dark(_ name: Substring) -> UIImage? {
        guard let n = name.split(separator: "_").last.flatMap({ Double($0) }) else { return nil }
        let ground = UIColor(hex: 0x151515), line = UIColor(hex: 0xBDBDBD)
        // (the number of a road's sign is how many letters it holds)
        if name.hasPrefix("box") {
            let size = CGSize(width: 6 + 6 * n, height: 15)
            return UIGraphicsImageRenderer(size: size).image { _ in
                let p = UIBezierPath(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 0.75, dy: 0.75), cornerRadius: 2)
                ground.setFill(); p.fill()
                UIColor(hex: 0x767676).setStroke(); p.lineWidth = 1; p.stroke()
            }
        }
        return UIGraphicsImageRenderer(size: CGSize(width: n + 2, height: n + 2)).image { _ in
            func disc(_ d: Double, _ c: UIColor) { c.setFill(); UIBezierPath(ovalIn: CGRect(x: (n + 2 - d) / 2, y: (n + 2 - d) / 2, width: d, height: d)).fill() }
            disc(n, line)
            guard name.contains("circle") else { return }
            disc(n - 2.5, ground)
            // a ring round a ring, or round a dot: the larger towns
            if name.hasPrefix("circle_circle") { disc(n - 5, line); disc(n - 7.5, ground) } else if name.hasPrefix("dot_circle") { disc(n - 5.5, line) }
        }
    }
}
