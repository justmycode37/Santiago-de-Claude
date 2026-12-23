import Foundation

/// Where vehicles are in a picture, found from their display text. The web app runs a vehicle detector (YOLOX); the
/// app bundles no model, so each block of display-like text OCR read stands for one vehicle: its box is the text block
/// grown down and sideways, so that the text sits in the box's upper band, where the display matcher looks. The
/// tracker then follows these boxes as it follows a detector's.
nonisolated enum DisplayRegions {
    /// Text this tall (share of the picture's height) is a sign or a poster seen close, not a vehicle's display.
    static let tallest = 0.22

    /// Blocks of text that may be one vehicle's display, as vehicle boxes. `exclude`: text that is known not to be a
    /// display (the stop's own name on its sign).
    static func vehicles(_ lines: [SeenText], exclude: (SeenText) -> Bool = { _ in false }) -> [VehicleDetection] {
        let usable = lines.filter { t in
            t.score >= 0.3 && !t.box.isEmpty && t.box.h <= tallest && !exclude(t)
                && (letters(t.text) >= 3 || DisplayText.words(t.text).contains(where: DisplayText.isRouteToken))
        }
        // join lines that stand together: about the same size, and close to each other
        var parent = Array(usable.indices)
        func root(_ i: Int) -> Int {
            var i = i
            while parent[i] != i { parent[i] = parent[parent[i]]; i = parent[i] }
            return i
        }
        for a in usable.indices {
            for b in usable.indices where b > a {
                let x = usable[a].box, y = usable[b].box
                let h = max(x.h, y.h), ratio = x.h / max(y.h, 1e-9)
                guard ratio >= 0.4, ratio <= 2.5 else { continue }
                let gapX = max(0, max(x.x, y.x) - min(x.maxX, y.maxX)), gapY = max(0, max(x.y, y.y) - min(x.maxY, y.maxY))
                if gapX <= h * 1.5 && gapY <= h * 1.2 { parent[root(b)] = root(a) }
            }
        }
        var groups: [Int: [SeenText]] = [:]
        var order: [Int] = []
        for i in usable.indices {
            let r = root(i)
            if groups[r] == nil { order.append(r) }
            groups[r, default: []].append(usable[i])
        }
        return order.compactMap { r -> VehicleDetection? in
            let g = groups[r]!
            guard g.map({ letters($0.text) }).reduce(0, +) >= 3 else { return nil }
            let band = g.dropFirst().reduce(g[0].box) { $0.union($1.box) }
            let lineH = g.map(\.box.h).max()!
            let w = band.w + lineH * 3, h = band.h + lineH * 4
            return VehicleDetection(box: TextBox(band.midX - w / 2, band.y - lineH * 0.6, w, h), score: 0.8)
        }
    }

    static func letters(_ s: String) -> Int { s.unicodeScalars.filter(DisplayText.isLetter).count }

    /// The band of a vehicle's box where its display is: what to read closely next.
    static func displayBand(_ vehicle: TextBox) -> TextBox {
        TextBox(vehicle.x, vehicle.y, vehicle.w, vehicle.h * 0.65)
    }
}
