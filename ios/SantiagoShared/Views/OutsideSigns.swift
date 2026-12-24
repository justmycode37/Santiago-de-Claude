import SwiftUI
import WidgetKit

// The app's own signs outside of it: a line's badge and the web's icons (Design/WebIcons.swift). Controls, Siri, the long press on the icon
// and the line beside the Lock Screen's clock take only the system's symbols.

/// A line's badge in small words, as `LineBadge(…, size: .small)` in the app; its size goes with the size of the text.
struct SmallBadge: View {
    let label: String
    let foreground: Color
    let background: Color
    var edge: Color?
    var font = Font.caption
    @Environment(\.widgetRenderingMode) private var mode

    var body: some View {
        // Where iOS draws in one colour (tinted, clear, the Lock Screen, StandBy at night) a filled badge would hide its own number: it is an outline there.
        let isFull = mode == .fullColor, shape = RoundedRectangle(cornerRadius: 4, style: .circular)
        Text(verbatim: label)
            .font(font.weight(.bold).monospacedDigit())
            .foregroundStyle(isFull ? AnyShapeStyle(foreground) : AnyShapeStyle(.primary))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .frame(minWidth: 24, minHeight: 20)
            .background { if isFull { shape.fill(background) } }
            .overlay { if !isFull { shape.strokeBorder(.primary.opacity(0.55), lineWidth: 1) } else if let edge { shape.strokeBorder(edge, lineWidth: 1) } }
    }
}

/// The sign before a platform that has changed.
struct ChangeSign: View {
    @ScaledMetric(relativeTo: .caption) private var size = 13.0
    var body: some View { Icon(WebIcon.K.alert, size: size, line: 2.4) }
}

extension TripNow {
    /// The web's icon of the step; the state names the system's symbol (Live/Model/TripNowMaker.swift).
    var icon: WebIcon {
        switch symbol {
        case "tram": WebIcon.K.tram
        case "bus.fill": WebIcon.K.bus
        case "ferry.fill": WebIcon.K.boat
        case "cablecar.fill": WebIcon.K.cable
        case "figure.walk": WebIcon.K.walk
        case "figure.walk.departure": WebIcon.Tour.off
        case "flag.checkered": WebIcon.K.flag
        case "arrow.triangle.turn.up.right.diamond": WebIcon.Bar.plan
        case "exclamationmark.triangle": WebIcon.K.alert
        default: WebIcon.K.rail
        }
    }
}
