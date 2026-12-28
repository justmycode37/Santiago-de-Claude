import CoreLocation
import UIKit

/// A station's level on the flat map: its plan, as the signs at the station have it. (Tilted, the world draws the level itself: `LevelPart`.)
enum LevelPlan {
    private static func ink(_ light: UInt32,
                            _ dark: UInt32) -> UIColor
    {
        UIColor { UIColor(
            hex: $0.userInterfaceStyle == .dark ? dark : light
        ) }
    }
    // (made once: two colours made anew are not equal, and all would be drawn again)
    private static let ground = ink(0xDDDDDC, 0x1D1E1E), floor = ink(0xFFFFFF, 0x3E4042), platform = ink(
        0xF1F1F1,
        0x4A4C4E
    ), wall = ink(0xB4B6B8, 0x6B6E70)
    private static let stairs = ink(0xC4C6C8, 0x5C5E60), track = ink(0x9A9EA1, 0x6B6E70)

    static func shapes(_ s: LevelScene, floor n: Int) -> [MapShape] {
        let p = s.plans[n]
        var out: [MapShape] = [], order = 0.0
        func add(
            _ id: String,
            _ g: MapShape.Geometry,
            fill: UIColor? = nil,
            stroke: UIColor? = nil,
            width: ZoomCurve = 1
        ) {
            order += 0.001
            out.append(MapShape(
                id: "plan.\(s.key).\(n).\(id)",
                geometry: g,
                stroke: stroke,
                width: width,
                fill: fill,
                cap: .butt,
                band: .areas,
                order: 10 + order,
                aboveLabels: true
            ))
        }
        for (k, r) in p.ground
            .enumerated() { add("ground\(k)", .area(r[0], holes: Array(r.dropFirst())), fill: ground) }
        if !p.tracks.isEmpty { add("tracks", .lines(p.tracks), stroke: track, width: .init([(16, 1.5), (19, 5)])) }
        for (k, r) in p.floors.enumerated() where !r.rings.isEmpty { add(
            "floor\(k)",
            .area(r.rings[0], holes: Array(r.rings.dropFirst())),
            fill: r.isPlatform ? platform : floor,
            stroke: wall,
            width: 0.75
        ) }
        for (k, r) in p.stairs.enumerated() { add("stairs\(k)", .area(r), fill: stairs) }
        if !p.walls.isEmpty { add("walls", .lines(p.walls), stroke: wall, width: .init([(16, 1), (19, 2.5)])) }
        return out
    }
}
