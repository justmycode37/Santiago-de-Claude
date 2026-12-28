import Foundation

/// A box in a picture: x, y, width, height, normalised 0–1, top-left origin.
nonisolated struct TextBox: Hashable, Sendable {
    var x: Double, y: Double, w: Double, h: Double

    init(_ x: Double, _ y: Double, _ w: Double, _ h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    var midX: Double { x + w / 2 }
    var midY: Double { y + h / 2 }
    var maxX: Double { x + w }
    var maxY: Double { y + h }
    var area: Double { w * h }

    func iou(_ b: TextBox) -> Double {
        let x0 = max(x, b.x), y0 = max(y, b.y), x1 = min(maxX, b.maxX), y1 = min(maxY, b.maxY)
        if x1 <= x0 || y1 <= y0 { return 0 }
        let inter = (x1 - x0) * (y1 - y0)
        return inter / max(0.000001, area + b.area - inter)
    }

    /// How much of this box lies inside `b`, 0–1.
    func share(inside b: TextBox) -> Double {
        let ix = max(0, min(maxX, b.maxX) - max(x, b.x)), iy = max(0, min(maxY, b.maxY) - max(y, b.y))
        return ix * iy / max(1e-9, area)
    }

    func offset(dx: Double, dy: Double) -> TextBox {
        TextBox(x + dx, y + dy, w, h)
    }

    /// Larger by so much on every side.
    func grown(dx: Double, dy: Double) -> TextBox {
        TextBox(x - dx, y - dy, w + 2 * dx, h + 2 * dy)
    }
}

/// One piece of text OCR read: what, where, how sure (0–1).
nonisolated struct SeenText: Hashable, Sendable {
    var text: String
    var box: TextBox
    var score: Double

    /// "9", "S7", "10E": nothing but what can be a line's number.
    var isLineNumber: Bool { text.wholeMatch(of: #/\s*[A-Za-z]{0,2}\s?[0-9]{1,3}[A-Za-z]?\s*/#) != nil }

    /// All that was read, line by line from the top left.
    static func inReadingOrder(_ found: [SeenText]) -> String {
        stableSorted(found) { a, b in
            abs(a.box.y - b.box.y) < min(a.box.h, b.box.h) / 2 ? a.box.x < b.box.x : a.box.y < b.box.y
        }.map(\.text).joined(separator: "\n")
    }
}

/// Where a vehicle is in the picture; score: the detector's.
nonisolated struct VehicleDetection: Hashable, Sendable {
    var box: TextBox
    var score: Double
}

nonisolated enum StopName {
    /// The stop's own name: "Bern, Zytglogge" → "Zytglogge".
    static func short(_ name: String?) -> String {
        (name ?? "").components(separatedBy: ",").last!.trimmingCharacters(in: .whitespaces)
    }
}

/// A sort that keeps equal elements in their order (as JavaScript's), which the camera's ties rely on.
nonisolated func stableSorted<T>(_ items: [T], by less: (T, T) -> Bool) -> [T] {
    items.enumerated().sorted { a, b in
        if less(a.element, b.element) { return true }
        if less(b.element, a.element) { return false }
        return a.offset < b.offset
    }.map(\.element)
}
