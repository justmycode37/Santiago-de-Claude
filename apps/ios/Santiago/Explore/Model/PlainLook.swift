import Foundation

/// What stands on a card without a photo: a colour of the kind of place, dark enough for white words (`PhotoShade`), and its symbol, large and quiet. The web has the same colours
/// (apps/web/src/explore/symbols.ts).
nonisolated struct PlainLook: Equatable, Sendable {
    var kind: String

    private static let tones: [String: Int] = [
        "museum": 0xA87842,
        "castle": 0x9C5A48,
        "zoo": 0x6F8441,
        "aquarium": 0x3B8292,
        "theme_park": 0xA85A70,
        "viewpoint": 0x4A7F9E,
        "tower": 0x8D6C58,
        "town": 0xB86F45,
        "park": 0x5A8A50,
        "bridge": 0x7A7396,
        "fountain": 0x3B8292
    ]
    private static let other = 0x95628A

    var pixel: PhotoGround.Pixel {
        let v = Self.tones[kind] ?? Self.other
        return PhotoGround.Pixel(
            red: Double(v >> 16 & 255) / 255,
            green: Double(v >> 8 & 255) / 255,
            blue: Double(v & 255) / 255
        )
    }

    /// How large the symbol is in a corner over the words; nil: they need the room.
    /// - Parameter top: so much stays free above it
    static func side(in size: CGSize, words: CGFloat, top: CGFloat) -> CGFloat? {
        let side = min(size.width * 0.34, (size.height - words - top) * 0.9, 150)
        return side >= 40 ? side : nil
    }
}

nonisolated extension Suggestion {
    /// Of a place that nothing else can stand for; nil: what one does there has an example (`photoKinds`), or it is still being asked about.
    var plainLook: PlainLook? {
        switch why {
        case .visit(let kind, _, _), .check(let kind), .sight(let kind): isAsked ? nil : PlainLook(kind: kind)
        case .event, .lifts, .trails, .hike: nil
        }
    }
}
