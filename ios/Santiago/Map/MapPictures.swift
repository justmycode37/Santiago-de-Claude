import UIKit

/// Pictures the style asks for by names that are not swisstopo's: the room of our own names (`NameRoom`), and the plates of the roads' numbers on the dark
/// map (`roadNumberPlate` in the web's src/map-style.ts).
enum MapPictures {
    static func image(_ name: String) -> UIImage? {
        NameRoom.image(name) ?? plate(name)
    }

    /// Points across, by how many letters the number has.
    private static let widths = [12.0, 18, 22, 28, 34, 38, 44, 50, 54, 60, 66, 72]

    private static func plate(_ name: String) -> UIImage? {
        let p = name.split(separator: "|")
        guard p.count == 3, p[0] == "rn", let n = Int(p[1]), widths.indices.contains(n - 1) else { return nil }
        let r = CGRect(x: 0, y: 0, width: widths[n - 1], height: 14)
        return UIGraphicsImageRenderer(size: r.size).image { _ in
            let p = UIBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerRadius: 2)
            UIColor(hex: 0x262B38).setFill(); p.fill()
            UIColor(hex: 0x5B6478).setStroke(); p.stroke()
        }
    }
}
