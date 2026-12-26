import SwiftUI

/// One of the web app's icons: its shapes as they are in its SVG, in the units of its box. The icons are in WebIcons.swift.
struct WebIcon {
    struct Part {
        enum Kind { case line, fill, both }
        var kind: Kind
        var path: Path
        /// Of its line where it is not the icon's.
        var width: CGFloat?
        var color: Color?
        var opacity = 1.0

        static func line(_ d: String, width: CGFloat? = nil, opacity: Double = 1) -> Part { Part(kind: .line, path: Path(SVGPath.path(d)), width: width, opacity: opacity) }
        static func fill(_ d: String, color: Color? = nil, opacity: Double = 1) -> Part { Part(kind: .fill, path: Path(SVGPath.path(d)), color: color, opacity: opacity) }
    }

    static let box = CGRect(x: 0, y: 0, width: 24, height: 24)
    /// Of its lines (`stroke-width`).
    var width: CGFloat
    var parts: [Part]
    var cap = CGLineCap.round

    init(width: CGFloat, _ parts: [Part], cap: CGLineCap = .round) { (self.width, self.parts, self.cap) = (width, parts, cap) }

    /// Filled as well (`fill: currentColor`): what is on.
    var solid: WebIcon {
        var icon = self
        for i in icon.parts.indices where icon.parts[i].kind == .line { icon.parts[i].kind = .both }
        return icon
    }
}

/// An icon at the web's size, in the foreground colour. VoiceOver hears of it from its button.
struct Icon: View {
    let icon: WebIcon
    let size: CGFloat

    init(_ icon: WebIcon, size: CGFloat = 22) { (self.icon, self.size) = (icon, size) }

    var body: some View {
        let scale = size / WebIcon.box.width
        ZStack {
            ForEach(icon.parts.indices, id: \.self) { i in
                let part = icon.parts[i], path = part.path.applying(CGAffineTransform(scaleX: scale, y: scale)), style = part.color.map(AnyShapeStyle.init) ?? AnyShapeStyle(.foreground)
                ZStack {
                    if part.kind != .line { path.fill(style) }
                    if part.kind != .fill { path.stroke(style, style: StrokeStyle(lineWidth: (part.width ?? icon.width) * scale, lineCap: icon.cap, lineJoin: .round)) }
                }
                .opacity(part.opacity)
            }
        }
        .frame(width: size, height: size)
        .environment(\.layoutDirection, .leftToRight) // (a shape is mirrored by itself where one reads from the right)
        .accessibilityHidden(true)
    }
}
