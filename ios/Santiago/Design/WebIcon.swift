import SwiftUI

/// One of the web app's icons: its shapes as they are in its SVG, in the units of its box. The icons are in WebIcons.swift, in groups by
/// where the web has them: `kIcon('rail', 20)` there is `Icon(WebIcon.K.rail, size: 20)` here.
struct WebIcon {
    struct Part {
        enum Kind { case line, fill, both }
        var kind: Kind
        var path: Path
        /// Of its line where it is not the icon's.
        var width: CGFloat?
        var color: Color?
        var opacity = 1.0

        static func line(_ d: String, width: CGFloat? = nil, opacity: Double = 1) -> Part { Part(kind: .line, path: Path(web: d), width: width, opacity: opacity) }
        static func fill(_ d: String, color: Color? = nil, opacity: Double = 1) -> Part { Part(kind: .fill, path: Path(web: d), color: color, opacity: opacity) }
        static func both(_ d: String, width: CGFloat? = nil, opacity: Double = 1) -> Part { Part(kind: .both, path: Path(web: d), width: width, opacity: opacity) }
    }

    var box = CGRect(x: 0, y: 0, width: 24, height: 24)
    /// Of its lines, where the web's CSS says nothing else (`stroke-width`).
    var width: CGFloat
    var parts: [Part]
    var cap = CGLineCap.round
    /// The disc or tile it stands on in a list, and its own colour there.
    var tile: Color?
    var ink = Color.white

    init(box: CGRect = CGRect(x: 0, y: 0, width: 24, height: 24), width: CGFloat, _ parts: [Part], cap: CGLineCap = .round, tile: Color? = nil, ink: Color = .white) {
        (self.box, self.width, self.parts, self.cap, self.tile, self.ink) = (box, width, parts, cap, tile, ink)
    }

    /// The same on a tile of another colour; on yellow the web draws in navy.
    func on(_ tile: Color) -> WebIcon {
        var icon = self
        (icon.tile, icon.ink) = (tile, tile == Palette.sun ? Palette.onBrand : .white)
        return icon
    }
}

/// An icon at the web's size, in the foreground colour. Say nothing about it to VoiceOver: what it stands beside, or its button, does.
struct Icon: View {
    let icon: WebIcon
    let size: CGSize
    let line: CGFloat?

    /// - Parameter line: the width of its lines in the units of its box, as `stroke-width` in the web's CSS; nil: as it is mostly shown.
    init(_ icon: WebIcon, size: CGFloat = 24, line: CGFloat? = nil) {
        self.init(icon, width: size, height: size * icon.box.height / icon.box.width, line: line)
    }
    init(_ icon: WebIcon, width: CGFloat, height: CGFloat, line: CGFloat? = nil) {
        (self.icon, self.size, self.line) = (icon, CGSize(width: width, height: height), line)
    }

    var body: some View {
        // (as SVG fits its box: whole, in the middle)
        let scale = min(size.width / icon.box.width, size.height / icon.box.height)
        let fit = CGAffineTransform(translationX: size.width / 2 - icon.box.midX * scale, y: size.height / 2 - icon.box.midY * scale).scaledBy(x: scale, y: scale)
        ZStack {
            ForEach(icon.parts.indices, id: \.self) { i in
                let part = icon.parts[i], path = part.path.applying(fit), style = part.color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.foreground)
                ZStack {
                    if part.kind != .line { path.fill(style) }
                    if part.kind != .fill {
                        path.stroke(style, style: StrokeStyle(lineWidth: (part.width ?? line ?? icon.width) * scale, lineCap: icon.cap, lineJoin: .round))
                    }
                }
                .opacity(part.opacity)
            }
        }
        .frame(width: size.width, height: size.height)
        .accessibilityHidden(true)
    }
}

/// An icon on its round disc: a search result's (`.results .icon`), a category's.
struct IconDisc: View {
    let icon: WebIcon
    var size: CGFloat = 36
    var glyph: CGFloat = 18
    var line: CGFloat = 2.2
    /// The disc where it is not the icon's own colour.
    var ground: Color?

    var body: some View {
        Icon(icon, size: glyph, line: line).foregroundStyle(icon.ink).frame(width: size, height: size).background(ground ?? icon.tile ?? Palette.navy, in: Circle())
    }
}

/// An icon on its tile at the start of a row in the settings (`.set-ic`).
struct IconTile: View {
    let icon: WebIcon

    var body: some View {
        Icon(icon, size: 20, line: 2.1).foregroundStyle(icon.ink).frame(width: 32, height: 32)
            .background(icon.tile ?? Palette.navy, in: RoundedRectangle(cornerRadius: 9, style: .circular))
    }
}

private extension Path {
    /// From the four commands scripts/build-web-look.mjs writes: M, L, C with absolute points, and Z.
    init(web d: String) {
        self.init()
        var command = Character("Z"), numbers: [CGFloat] = [], digits = ""
        func point(_ i: Int) -> CGPoint { CGPoint(x: numbers[i], y: numbers[i + 1]) }
        func endNumber() { if let n = Double(digits) { numbers.append(n) }; digits = "" }
        func endCommand() {
            endNumber()
            switch (command, numbers.count) {
            case ("M", 2): move(to: point(0))
            case ("L", 2): addLine(to: point(0))
            case ("C", 6): addCurve(to: point(4), control1: point(0), control2: point(2))
            case ("Z", _): if !isEmpty { closeSubpath() }
            default: assertionFailure("\(command) in \(d)")
            }
            numbers = []
        }
        for (i, c) in d.enumerated() {
            if c.isLetter {
                if i > 0 { endCommand() }
                command = c
            } else if c == " " { endNumber() } else { digits.append(c) }
        }
        endCommand()
    }
}
