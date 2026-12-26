import UIKit

/// A community event on the map: a card with its photo, its title and when it is, whose tip stands on the place (`.ev-card` in the web's index.html).
extension MapIcon {
    /// How large a card is, with room beside the next one: what the photo of another would lie on is not shown (`EventsStore.venues`).
    nonisolated static let eventRoom = CGSize(width: 158, height: 202)
    /// Pixels of its photo's longer side.
    static let eventPhoto = 450

    static func event(_ e: CommunityEvent, photo: UIImage?) -> MapIcon {
        let title = UIFont.web(13, 700, .map), small = UIFont.web(11, 400, .map), width: CGFloat = 150, tail: CGFloat = 10
        let words = wrapped(e.title, title, leading: 15.6, ink: .label), room = width - 18
        let high = min(ceil(words.boundingRect(with: CGSize(width: room, height: .infinity), options: [.usesLineFragmentOrigin], context: nil).height), 32)
        let when = (e.areaOnly == true ? String(localized: "Town area") + " · " : "") + e.when
        let body = photo == nil ? 6 + high + 3 + 14 + 6 : 186, size = CGSize(width: width, height: body + tail)
        return MapIcon(key: "event|\(e.id)|\(photo != nil)", size: size, bleed: 24, anchor: CGPoint(x: 0.5, y: 1)) { g, r, theme in
            let card = CGRect(x: r.minX, y: r.minY, width: width, height: body), ground = UIColor(hex: theme.dark ? 0x2C2C2E : 0xFFFFFF)
            let ink = UIColor(hex: theme.dark ? 0xFFFFFF : 0x1C1C1E)
            // (a square of 14 on its corner, 7 under the card's edge)
            let shape = UIBezierPath(roundedRect: card, cornerRadius: 16), tip = UIBezierPath(roundedRect: CGRect(x: -7, y: -7, width: 14, height: 14), byRoundingCorners: .bottomRight, cornerRadii: CGSize(width: 3, height: 3))
            tip.apply(CGAffineTransform(translationX: card.midX, y: card.maxY).rotated(by: .pi / 4))
            g.saveGState()
            g.setShadow(offset: CGSize(width: 0, height: 6), blur: 24, color: UIColor.black.withAlphaComponent(theme.dark ? 0.45 : 0.14).cgColor)
            g.beginTransparencyLayer(auxiliaryInfo: nil)
            ground.setFill()
            tip.fill()
            shape.fill()
            g.endTransparencyLayer()
            g.restoreGState()
            var top = card.minY + 6
            if let photo {
                let frame = CGRect(x: card.minX, y: card.minY, width: width, height: 124), k = max(frame.width / photo.size.width, frame.height / photo.size.height)
                g.saveGState()
                shape.addClip()
                g.clip(to: frame)
                photo.draw(in: CGRect(x: frame.midX - photo.size.width * k / 2, y: frame.midY - photo.size.height * k / 2, width: photo.size.width * k, height: photo.size.height * k))
                g.restoreGState()
                top += 124
            }
            wrapped(e.title, title, leading: 15.6, ink: ink).draw(with: CGRect(x: card.minX + 9, y: top, width: room, height: high), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
            wrapped(when, small, leading: 13.75, ink: ink).draw(with: CGRect(x: card.minX + 9, y: top + high + 3, width: room, height: 14), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        }
    }

    private static func wrapped(_ s: String, _ font: UIFont, leading: CGFloat, ink: UIColor) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        (p.minimumLineHeight, p.maximumLineHeight, p.lineBreakMode) = (leading, leading, .byWordWrapping)
        return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: ink, .paragraphStyle: p])
    }
}
