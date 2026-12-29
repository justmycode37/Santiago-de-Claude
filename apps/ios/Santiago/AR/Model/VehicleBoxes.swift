import Foundation

/// The vehicle detector's numbers as boxes (apps/web/src/ppocr.ts `yoloxDecode`): YOLOX-tiny on a 416 × 416 picture with the photo at its
/// top left. One row per place it looks at: box centre x and y, width, height (pixels of that picture), how sure it is of an object, and how
/// much it is a bus, a train (trams too), or the likeliest of COCO's other 78 classes.
nonisolated enum VehicleBoxes {
    static let side = 416.0
    static let columns = 8
    /// The least score of a box, how far two boxes of one vehicle overlap, and how many there can be.
    static let minScore: Float = 0.3, sameOverlap = 0.45, most = 6

    /// `width`, `height`: the photo's size.
    static func decode(_ rows: UnsafeBufferPointer<Float>, width: Double, height: Double) -> [VehicleDetection] {
        let scale = min(side / width, side / height)
        var found: [VehicleDetection] = []
        for at in stride(from: 0, to: rows.count - columns + 1, by: columns) {
            let object = rows[at + 4]
            guard object >= minScore else { continue }
            let vehicle = max(rows[at + 5], rows[at + 6])
            guard vehicle >= rows[at + 7], object * vehicle >= minScore else { continue }
            let cx = Double(rows[at]), cy = Double(rows[at + 1]), hw = Double(rows[at + 2]) / 2,
                hh = Double(rows[at + 3]) / 2
            let x0 = max(0, (cx - hw) / scale), y0 = max(0, (cy - hh) / scale)
            let x1 = min(width, (cx + hw) / scale), y1 = min(height, (cy + hh) / scale)
            guard x1 > x0, y1 > y0 else { continue }
            found.append(VehicleDetection(
                box: TextBox(x0 / width, y0 / height, (x1 - x0) / width, (y1 - y0) / height),
                score: Double(object * vehicle)
            ))
        }
        var kept: [VehicleDetection] = []
        for f in stableSorted(found, by: { $0.score > $1.score })
            where kept.allSatisfy({ $0.box.iou(f.box) < sameOverlap })
        {
            kept.append(f)
            if kept.count == most { break }
        }
        return kept
    }

    /// What to read closely of a vehicle: its box a little wider, down to a bit below the middle, where displays are.
    static func displayBand(_ v: TextBox) -> TextBox {
        TextBox(v.x - v.w * 0.04, v.y, v.w * 1.08, v.h * 0.55)
    }
    /// Every fourth time, a band across the road instead: a vehicle too far to be found.
    static let road = TextBox(0, 0.2, 1, 0.5)
}
