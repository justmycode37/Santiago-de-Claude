import CoreLocation
import UIKit

/// A marker's picture: drawn once per look (`key`, light or dark) and kept, so hundreds of markers share a few images.
struct MapIcon: Equatable {
    /// Names the picture: two icons with one key look the same.
    var key: String
    /// What counts as the icon for taps and names; a shadow may reach `bleed` points beyond it.
    var size: CGSize
    var bleed: CGFloat = 0
    /// The point of the icon that stands on the coordinate (0…1): the middle, or the tip of a pin.
    var anchor = CGPoint(x: 0.5, y: 0.5)
    var draw: (CGContext, CGRect, MapTheme) -> Void

    static func == (a: MapIcon, b: MapIcon) -> Bool {
        a.key == b.key && a.size == b.size && a.anchor == b.anchor
    }

    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.countLimit = 1200; c.totalCostLimit = CacheRoom.here.icons; return c
    }()

    /// The pictures of the icons and names that are not on the map go: each is drawn again when it is needed.
    static func memoryIsShort() {
        cache.removeAllObjects()
        MapNameStyle.forgetPictures()
    }

    func image(_ theme: MapTheme) -> UIImage {
        let id = "\(key)|\(size.width)x\(size.height)|\(theme.dark)|\(theme.satellite)|\(theme.strong)" as NSString
        if let hit = Self.cache.object(forKey: id) { return hit }
        let full = CGSize(width: size.width + 2 * bleed, height: size.height + 2 * bleed)
        let image = UIGraphicsImageRenderer(size: full).image { r in
            theme.traits.performAsCurrent { draw(
                r.cgContext,
                CGRect(origin: CGPoint(x: bleed, y: bleed), size: size),
                theme
            ) }
        }
        Self.cache.setObject(image, forKey: id, cost: image.bytes)
        return image
    }
}

private extension UIImage {
    /// What it takes in memory.
    var bytes: Int { cgImage.map { $0.bytesPerRow * $0.height } ?? 0 }
}

/// A thing at a point of the map.
struct MapMarker: Identifiable, Equatable {
    var id: String
    var coordinate: CLLocationCoordinate2D
    var icon: MapIcon
    /// Its name, shown beside it where there is room (`MapLabelLayout`).
    var name: String?
    var nameStyle = MapNameStyle.place
    /// Whose name goes first where there is not room for all: smaller first.
    var importance = 0.0
    var band = MapBand.pins
    /// 0…1 within the band, higher on top.
    var order = 0.0
    var alpha = 1.0
    /// At which zooms it is there; it comes and goes while the map is moved.
    var zooms = ZoomSpan.all
    /// How its size and strength follow the zoom.
    var scale: ZoomCurve = 1
    var fade: ZoomCurve = 1
    /// The open one: larger, on top, its name always there.
    var selected = false
    /// Turned to a direction on the ground (degrees from north), with the map.
    var rotation: Double?
    /// It lies on the ground and does not stand on it: as the map tilts it is seen from the side. `isFoot`: and only then.
    var liesFlat = false, isFoot = false
    /// What a tap on it means next to others; nil: it cannot be tapped.
    var rank: MapTapRank?
    /// A long press takes hold of it, and it can be let go at another place (`MapLayer.moved`).
    var isMovable = false
    /// What VoiceOver says; nil: the name of one that can be tapped, nothing for another.
    var spoken: String?
    /// On a level of a station that is looked at: metres above the sea. nil: on the land.
    var height: Double?
    /// A railway station's: no vehicle's badge lies on its name.
    var isStation = false

    static func == (a: MapMarker, b: MapMarker) -> Bool {
        a.id == b.id && a.coordinate.latitude == b.coordinate.latitude && a.coordinate.longitude == b.coordinate
            .longitude && a.icon == b.icon
            && a.name == b.name && a.nameStyle == b.nameStyle && a.importance == b.importance && a.band == b.band && a
            .order == b.order
            && a.alpha == b.alpha && a.zooms == b.zooms && a.scale == b.scale && a.fade == b.fade && a.selected == b
            .selected && a.rotation == b.rotation && a.rank == b.rank && a.spoken == b.spoken && a.isStation == b
            .isStation && a.height == b.height && a.isMovable == b.isMovable && a.liesFlat == b.liesFlat && a
            .isFoot == b.isFoot
    }
}

extension MapMarker {
    /// How large the picture of its name is; nil: it has none, or it is not known and was not to be measured.
    func nameSize(_ theme: MapTheme, orMeasure may: Bool = true) -> CGSize? {
        name.flatMap { nameStyle.size(
            $0,
            theme,
            orMeasure: may
        ) }
    }

    /// Where its name can go beside the icon, the best place first.
    func nameRects(icon: CGRect, size: CGSize) -> [CGRect] {
        nameStyle.sides.map { PlacedMarker.nameRect($0, icon: icon, size: size) }
    }

    /// What stands on the ground and is no more than that goes behind a mountain with it; what the traveller looks for does not.
    var goesBehindLand: Bool { !selected && (band == .base || band == .stops || band == .places) }
}

/// How a name on the map is written.
struct MapNameStyle: Hashable {
    enum Side: Hashable { case below, right, left, above }
    var size: CGFloat = 11.5
    var weight: UIFont.Weight = .medium
    /// Light and dark ink; nil: the map's own (near black, white). On satellite pictures all are white: on dark roofs and woods no colour can be read.
    var ink: UInt32?
    var darkInk: UInt32?
    var maxWidth: CGFloat = 120
    var lines = 1
    /// Where it may go, the best place first.
    var sides: [Side] = [.below]

    static let place = MapNameStyle()

    private static let cache: NSCache<NSString, UIImage> = {
        let c = NSCache<NSString, UIImage>(); c.countLimit = 800; c.totalCostLimit = CacheRoom.here.names; return c
    }()
    fileprivate static func forgetPictures() {
        cache.removeAllObjects()
    }
    /// How far the halo reaches beyond the letters.
    static let halo: CGFloat = 2

    private struct SizeKey: Hashable { var text: String, style: MapNameStyle, scale: CGFloat }
    private static var sizes: [SizeKey: CGSize] = [:]

    /// How large the picture of a name is, without drawing it; nil: not known, and it was not to be measured.
    func size(_ text: String, _ theme: MapTheme, orMeasure may: Bool = true) -> CGSize? {
        let key = SizeKey(text: text, style: self, scale: theme.textScale)
        if let s = Self.sizes[key] { return s }
        guard may else { return nil }
        let l = lay(text, theme)
        if Self.sizes.count > 4000 { Self.sizes = [:] }
        let size = CGSize(width: l.area.width + 2 * Self.halo, height: l.area.height + 2 * Self.halo)
        Self.sizes[key] = size
        return size
    }

    private static let options: NSStringDrawingOptions = [.usesLineFragmentOrigin, .truncatesLastVisibleLine]

    func color(_ theme: MapTheme) -> UIColor {
        if theme.satellite { return .white }
        return theme.dark ? darkInk.map { UIColor(hex: $0) } ?? .white : ink
            .map { UIColor(hex: $0) } ?? UIColor(hex: 0x151515)
    }

    private func lay(_ text: String, _ theme: MapTheme) -> (base: [NSAttributedString.Key: Any], area: CGRect) {
        let p = NSMutableParagraphStyle()
        p.alignment = sides.first == .right ? .left : sides.first == .left ? .right : .center
        p.lineBreakMode = lines == 1 ? .byTruncatingTail : .byWordWrapping
        let font = UIFont.systemFont(ofSize: size * theme.textScale, weight: weight)
        let base: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: p, .foregroundColor: color(theme)]
        let limit = CGSize(
            width: maxWidth * theme.textScale,
            height: lines == 1 ? font.lineHeight * 1.2 : font.lineHeight * CGFloat(lines) + 2
        )
        let box = (text as NSString).boundingRect(with: limit, options: Self.options, attributes: base, context: nil)
        return (
            base,
            CGRect(
                x: Self.halo,
                y: Self.halo,
                width: ceil(min(box.width, limit.width)),
                height: ceil(min(box.height, limit.height))
            )
        )
    }

    func image(_ text: String, _ theme: MapTheme) -> UIImage {
        let id = "\(text)|\(hashValue)|\(theme.night)|\(theme.satellite)|\(theme.textScale)" as NSString
        if let hit = Self.cache.object(forKey: id) { return hit }
        let (base, area) = lay(text, theme)
        // (on satellite pictures the edge swisstopo's names of streets and places have there)
        let halo = theme.satellite ? UIColor(hex: 0x303030).withAlphaComponent(0.9) : theme
            .dark ? UIColor(hex: 0x151515).withAlphaComponent(0.85) : UIColor(
                white: 1,
                alpha: 0.9
            )
        var edge = base
        edge[.foregroundColor] = nil
        edge[.strokeWidth] = 2 * Self.halo / (size * theme.textScale) * 100
        edge[.strokeColor] = halo
        let image = UIGraphicsImageRenderer(size: CGSize(
            width: area.width + 2 * Self.halo,
            height: area.height + 2 * Self.halo
        )).image { r in
            r.cgContext.setLineJoin(.round)
            (text as NSString).draw(with: area, options: Self.options, attributes: edge, context: nil)
            (text as NSString).draw(with: area, options: Self.options, attributes: base, context: nil)
        }
        Self.cache.setObject(image, forKey: id, cost: image.bytes)
        return image
    }
}

/// A marker on the map, with its view while it is on the screen.
final class PlacedMarker {
    /// Where it is, or is on its way to.
    var coordinate: CLLocationCoordinate2D
    /// Where it is seen this moment.
    var seenAt: CLLocationCoordinate2D
    var marker: MapMarker
    unowned let surface: MapSurface
    var view: MarkerView?
    /// A finger has hold of it: larger, and over the others.
    var isLifted = false
    /// Which of the style's sides the name is at; nil: no room for it.
    var nameSide: Int?
    /// The map's zoom is not one of its own.
    private(set) var isOut = false
    private(set) var scale = 1.0
    private var fade = 1.0
    /// Nothing more important lies where it would (`MapSignRoom`). A place's sign waits until that is known.
    var hasRoom: Bool
    /// How strongly it is drawn where it has room.
    var strength: Double { isOut || isBehind ? 0 : marker.alpha * fade }
    /// How strongly it is drawn now.
    var alpha: Double { hasRoom ? strength : 0 }
    /// The ground's height above the sea where it was last seen, and which land that was read from.
    var land: (ground: SignGround, at: CLLocationCoordinate2D, version: Int)?
    /// Land is between the eye and it.
    private(set) var isBehind = false
    /// (its view is needed until it has faded)
    private(set) var fadesUntil: CFTimeInterval = 0
    func goes(behind: Bool, at now: CFTimeInterval) {
        isBehind = behind
        fades(at: now)
    }
    func fades(at now: CFTimeInterval) {
        fadesUntil = now + 0.2
    }
    /// There for names, taps and VoiceOver.
    var isThere: Bool { alpha > 0.05 }

    init(_ marker: MapMarker, surface: MapSurface, zoom: Double) {
        self.marker = marker
        self.surface = surface
        coordinate = marker.coordinate
        seenAt = marker.coordinate
        hasRoom = marker.band != .places
        zoomed(zoom)
    }

    /// Takes on the look it has at a zoom; → whether that is another to the eye, and whether it came or went.
    @discardableResult
    func zoomed(_ zoom: Double) -> (changed: Bool, went: Bool) {
        let out = !marker.zooms.contains(zoom), s = marker.scale.value(at: zoom), f = marker.fade.value(at: zoom)
        let went = out != isOut || (f > 0.05) != (fade > 0.05)
        guard went || abs(s - scale) >= 0.005 || abs(f - fade) >= 0.02 || (f != fade && (f == 0 || f == 1))
        else { return (
            false,
            false
        ) }
        (isOut, scale, fade) = (out, s, f)
        return (true, went)
    }

    /// How much the open one is larger.
    static let grown = 1.25

    /// Where the icon is on the screen, for its coordinate at `p`.
    func iconRect(at p: CGPoint) -> CGRect {
        let i = marker.icon, k = scale * (marker.selected ? Self.grown : 1), w = i.size.width * k, h = i.size.height * k
        return CGRect(x: p.x - i.anchor.x * w, y: p.y - i.anchor.y * h, width: w, height: h)
    }

    /// What its name takes of the map, while it is shown and stays where it is.
    func nameRoom(_ theme: MapTheme) -> NameRoom.Taken? {
        guard let side = nameSide, coordinate.latitude == seenAt.latitude, coordinate.longitude == seenAt.longitude,
              let size = marker.nameSize(theme, orMeasure: false) else { return nil }
        let icon = iconRect(at: .zero), places = marker.nameRects(icon: icon, size: size)
        return side < places.count ? NameRoom.Taken(at: coordinate, area: places[side].union(icon)) : nil
    }

    /// The icon, and its name while that is shown, for the names the world draws.
    func addSigns(to all: inout [WorldSign], _ theme: MapTheme) {
        let icon = iconRect(at: .zero)
        all.append(WorldSign(at: seenAt, area: icon))
        guard let side = nameSide, side < marker.nameStyle.sides.count, let size = marker.nameSize(
            theme,
            orMeasure: false
        ) else { return }
        all.append(WorldSign(at: seenAt, area: Self.nameRect(marker.nameStyle.sides[side], icon: icon, size: size)))
    }

    /// What VoiceOver says of it: of one that can be tapped its name too, of another only what is meant to be said.
    var spoken: String? { isThere ? marker.spoken ?? (marker.rank == nil ? nil : marker.name) : nil }

    /// Where a name of this size goes on that side of the icon.
    static func nameRect(_ side: MapNameStyle.Side, icon: CGRect, size: CGSize) -> CGRect {
        let gap = 2 - MapNameStyle.halo
        switch side {
        case .below: return CGRect(
                x: icon.midX - size.width / 2,
                y: icon.maxY + gap,
                width: size.width,
                height: size.height
            )
        case .above: return CGRect(
                x: icon.midX - size.width / 2,
                y: icon.minY - gap - size.height,
                width: size.width,
                height: size.height
            )
        case .right: return CGRect(
                x: icon.maxX + gap + 1,
                y: icon.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        case .left: return CGRect(
                x: icon.minX - gap - 1 - size.width,
                y: icon.midY - size.height / 2,
                width: size.width,
                height: size.height
            )
        }
    }
}

/// A marker's view: two pictures, the icon and the name. Its anchor stands on the marker's place.
final class MarkerView: UIView {
    private let iconView = UIImageView()
    private let nameView = UIImageView()
    private var shownSelected = false
    private var turn: CGFloat = 0
    fileprivate(set) weak var marked: PlacedMarker?

    init() {
        super.init(frame: .zero)
        addSubview(nameView)
        addSubview(iconView)
        nameView.alpha = 0
    }

    required init?(coder: NSCoder) {
        fatalError("not from a storyboard")
    }

    /// Takes over for a marker, as new.
    func take(_ a: PlacedMarker) {
        layer.removeAllAnimations()
        nameView.layer.removeAllAnimations()
        iconView.layer.removeAllAnimations()
        nameView.alpha = 0
        iconView.transform = .identity
        (shownSelected, turn, marked, isHidden) = (false, 0, a, false)
        a.view = self
    }

    func update(theme: MapTheme, heading: Double, animated: Bool) {
        guard let a = marked else { return }
        let m = a.marker, size = m.icon.size, anchor = m.icon.anchor
        if bounds.size != size { bounds = CGRect(origin: .zero, size: size) }
        if layer.anchorPoint != anchor { layer.anchorPoint = anchor }
        iconView.image = m.icon.image(theme)
        alpha = a.alpha
        layer
            .zPosition = CGFloat(a.isLifted ? MapBand.user.zPriority(order: 1) : m.selected ? m.band
                .zPriority(order: 1) : m.band.zPriority(order: m.order * 0.9))
        iconView.bounds = CGRect(origin: .zero, size: iconView.image?.size ?? size)
        // (with a bleed the anchor of the picture is not that of the icon)
        let full = iconView.bounds.size, b = m.icon.bleed
        iconView.layer.anchorPoint = CGPoint(
            x: (b + anchor.x * size.width) / max(full.width, 1),
            y: (b + anchor.y * size.height) / max(full.height, 1)
        )
        iconView.center = CGPoint(x: anchor.x * size.width, y: anchor.y * size.height)
        if let r = m.rotation { turn = CGFloat((r - heading) * .pi / 180) } else { turn = 0 }
        let isLarge = m.selected || a.isLifted
        if isLarge != shownSelected {
            shownSelected = isLarge
            let still = !animated || UIAccessibility.isReduceMotionEnabled
            UIView.animate(
                withDuration: still ? 0 : 0.45,
                delay: 0,
                usingSpringWithDamping: 0.6,
                initialSpringVelocity: 0.4,
                options: [.allowUserInteraction, .beginFromCurrentState]
            ) { self.applyTransform() }
        } else {
            applyTransform()
        }
        speak()
        placeName(theme: theme, animated: false)
    }

    private func applyTransform() {
        let s = (marked?.scale ?? 1) * (shownSelected ? PlacedMarker.grown : 1)
        var t = CGAffineTransform(rotationAngle: turn).scaledBy(x: s, y: s)
        let m = marked?.marker, pitch = m?.liesFlat == true || m?.isFoot == true ? marked?.surface.camera.pitch ?? 0 : 0
        if m?.liesFlat == true { t = t.concatenating(CGAffineTransform(scaleX: 1, y: cos(pitch * .pi / 180))) }
        iconView.transform = t
        iconView.alpha = m?.isFoot == true ? min(1, pitch / 20) : 1
    }

    /// The map turned, or tilted.
    func turned(heading: Double) {
        guard let r = marked?.marker.rotation else { return }
        turn = CGFloat((r - heading) * .pi / 180)
        applyTransform()
    }

    private func speak() {
        let said = marked?.spoken, m = marked?.marker
        isAccessibilityElement = said != nil
        accessibilityLabel = said
        accessibilityTraits = m?.rank == nil ? .staticText : m?.selected == true ? [.button, .selected] : .button
    }

    /// The zoom gave it another size or strength, or it came or went.
    func zoomed(theme: MapTheme, went: Bool) {
        guard let a = marked else { return }
        applyTransform()
        if went {
            speak()
            UIView
                .animate(withDuration: 0.2, delay: 0, options: [.allowUserInteraction, .beginFromCurrentState]) {
                    self.alpha = a.alpha
                }
        } else {
            alpha = a.alpha
        }
        if a.nameSide != nil { placeName(theme: theme, animated: false) }
    }

    /// Shows the name on the side it has room at, or hides it.
    func placeName(theme: MapTheme, animated: Bool) {
        guard let a = marked else { return }
        let m = a.marker
        var show = false
        if let side = a.nameSide, side < m.nameStyle.sides.count, let name = m.name {
            let image = m.nameStyle.image(name, theme)
            show = true
            nameView.image = image
            let icon = a.iconRect(at: CGPoint(
                x: m.icon.anchor.x * m.icon.size.width,
                y: m.icon.anchor.y * m.icon.size.height
            ))
            nameView.frame = m.nameRects(icon: icon, size: image.size)[side]
        }
        let to: CGFloat = show ? 1 : 0
        guard nameView.alpha != to else { return }
        if animated { UIView.animate(
            withDuration: 0.18,
            delay: 0,
            options: [.allowUserInteraction, .beginFromCurrentState]
        ) { self.nameView.alpha = to } } else { nameView.alpha = to }
    }

    override func accessibilityActivate() -> Bool {
        guard let a = marked, a.marker.rank != nil else { return false }
        a.surface.host.activated(a.marker.id, of: a.surface, at: a.coordinate)
        return true
    }
}
