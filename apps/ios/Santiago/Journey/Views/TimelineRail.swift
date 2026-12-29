import SwiftUI

/// What runs down beside a row of the timeline: a line in its colour, the dots of a walk, or two lines beside each other where a
/// change works at several stops.
enum Rail: Equatable {
    case line(Color)
    case walk
    /// The ride left and the ride boarded; one of them may not be there yet, or any more.
    case lanes(from: Color?, to: Color?)
    /// The boarded one swings back to the middle, to go on as the next ride.
    case swing(from: Color?, to: Color)

    /// A ride's line in its colour; grey where it does not run.
    static func ink(_ line: ShownLine,
                    isCancelled: Bool) -> Color
    {
        isCancelled ? cancelled : LineColors.color(for: line).stroke
    }
    private static let cancelled = Color(light: 0x8C8C8C, dark: 0x8E8E8E, strong: (0x5C5C5C, 0xB4B4B4))

    static let width = 40.0
    static let middle = 14.0, second = 29.0
    /// How thick a line is, half of it.
    static let half = 5.0
}

extension EnvironmentValues {
    /// How strongly the rows of a step are drawn (`JourneyStepsView`).
    @Entry var railFade = RailFade()
}

/// A row of the timeline: a time, a mark on the rail, and what there is to say. With very large text the time stands above the words. A line has
/// round ends wherever it begins or ends.
struct RailRow<Time: View, Mark: View, Content: View>: View {
    var above: Rail?
    var below: Rail?
    var padding = 9.0
    /// What runs into it from above comes out of no other row: it begins at this one's upper edge.
    var begins = false
    /// The ring round its mark. It is drawn with the strip, which is cut out under it.
    var ring: RailRing?
    /// It is its step's first, its last row: the strip goes over into the next step there.
    var isFirst = false, isLast = false
    /// What it says and its mark are weaker (a stop where a change does not work); the strip is not. A step set aside (`railFade`) is the other way
    /// round: strip and mark are weaker, and all that can be read or tapped stays as strong as it is.
    var faint = 1.0
    @ViewBuilder var time: () -> Time
    @ViewBuilder var mark: () -> Mark
    @ViewBuilder var content: () -> Content

    @ScaledMetric(relativeTo: .subheadline) private var timeWidth = 54.0
    @ScaledMetric(relativeTo: .body) private var line = 22.0
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.railFade) private var fade
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let big = size.isAccessibilitySize, motion: Animation? = still ? nil : .snappy(duration: 0.25)
        HStack(alignment: .top, spacing: 0) {
            // (the clear views keep the columns where a row has no time or no mark: the frame of an empty view takes no room)
            if !big {
                ZStack { Color.clear.frame(height: 0); time() }.frame(width: timeWidth, alignment: .leading)
                    .frame(minHeight: line).animation(motion) { $0.opacity(faint) }
            }
            ZStack { Color.clear; mark(); if let ring { ring.sign(fade.own).animation(motion, value: fade.own) } }
                .frame(
                    width: Rail.middle * 2,
                    height: line
                ).frame(width: Rail.width, alignment: .leading)
                .animation(motion) { $0.opacity(fade.own * faint) }
            VStack(alignment: .leading, spacing: 5) {
                if big { time() }
                content()
            }
            .frame(maxWidth: .infinity, minHeight: line, alignment: .leading)
            .animation(motion) { $0.opacity(faint) }
            .padding(.leading, 6)
        }
        .padding(.vertical, padding)
        .background(alignment: .leading) {
            let strength = RailStrength(fade, isFirst: isFirst, isLast: isLast)
            RailLines(
                above: above,
                below: below,
                begins: begins,
                ring: ring,
                faint: faint,
                at: padding + line / 2,
                strength: strength
            )
            .animation(motion, value: strength)
            .padding(.vertical, -RailLines.lap).frame(width: Rail.width).padding(.leading, big ? 0 : timeWidth)
        }
    }
}

/// The strip beside a row with the ring on it, drawn as one thing in full and then made weaker as one: nothing of it lies half seen over
/// something else of it.
private struct RailLines: View, Animatable {
    let above: Rail?
    let below: Rail?
    let begins: Bool
    let ring: RailRing?
    let faint: Double
    let at: Double
    var strength: RailStrength

    /// The drawing goes a point over the row's edges: where the strip is in full it reaches into the next row there (no seam), else it ends at the edge
    /// (two weak ones over each other are a brighter line).
    static let lap = 1.0

    var animatableData: AnimatablePair<Double, AnimatablePair<Double, Double>> {
        get { .init(strength.own, .init(strength.top, strength.bottom)) }
        set { strength = RailStrength(own: newValue.first, top: newValue.second.first, bottom: newValue.second.second) }
    }

    var body: some View {
        Canvas { context, size in
            let height = size.height - Self.lap * 2, y0 = strength.top >= 1 && !begins ? -Self.lap : 0,
                y1 = strength.bottom >= 1 ? height + Self.lap : height
            context.drawLayer { c in
                c.translateBy(x: 0, y: Self.lap)
                lines(c, height, y0, y1)
                if let ring { ring.draw(c, at: at, strength.own, faint) }
                guard !strength.isFull else { return }
                // (a ring the strip ends at has one strength; past a dot it goes on)
                let half = (ring?.size.height ?? 0) / 2, ends = ring != nil && above != below,
                    over = ends ? at - half : height, under = ends ? height - at - half : height
                let stops = strength.stops(height: height, over: over, under: under).map { Gradient.Stop(
                    color: .black.opacity($0.strength),
                    location: height > 0 ? $0.y / height : 0
                ) }
                c.blendMode = .destinationIn
                c.fill(
                    Path(CGRect(x: 0, y: -Self.lap, width: size.width, height: size.height)),
                    with: .linearGradient(Gradient(stops: stops), startPoint: .zero, endPoint: CGPoint(x: 0, y: height))
                )
            }
        }
        .flipsForRightToLeftLayoutDirection(true)
        .accessibilityHidden(true)
    }

    /// The two columns a rail's lines stand in.
    private static func columns(_ rail: Rail?) -> [Color?] {
        switch rail {
        case .line(let c): [c, nil]
        case .lanes(let from, let to): [from, to]
        case .walk, .swing, nil: [nil, nil]
        }
    }

    /// - Parameters:
    ///   - y0: where what comes from the row above begins
    ///   - y1: and where what goes on ends
    private func lines(_ c: GraphicsContext, _ height: Double, _ y0: Double, _ y1: Double) {
        let r = Rail.half
        func bar(_ x: Double, _ color: Color, _ a: Double, _ b: Double, top: Bool = false, foot: Bool = false) {
            c.fill(
                UnevenRoundedRectangle(topLeadingRadius: top ? r : 0, bottomLeadingRadius: foot ? r : 0,
                                       bottomTrailingRadius: foot ? r : 0, topTrailingRadius: top ? r : 0,
                                       style: .circular).path(in: CGRect(
                    x: x - r,
                    y: a,
                    width: r * 2,
                    height: max(0, b - a)
                )),
                with: .color(color)
            )
        }
        if case .swing(let from, let to)? = above {
            if let from { bar(Rail.middle, from, y0, max(r, height / 2 - 4), foot: true) }
            var p = Path()
            p.move(to: CGPoint(x: Rail.second, y: y0))
            p.addLine(to: CGPoint(x: Rail.second, y: 0))
            p.addCurve(
                to: CGPoint(x: Rail.middle, y: height),
                control1: CGPoint(x: Rail.second, y: height),
                control2: CGPoint(x: Rail.middle, y: height / 3)
            )
            p.addLine(to: CGPoint(x: Rail.middle, y: y1))
            c.stroke(p, with: .color(to), lineWidth: r * 2)
            return
        }
        for (x, (a, b)) in zip([Rail.middle, Rail.second], zip(Self.columns(above), Self.columns(below))) {
            if let a, a == b { bar(x, a, y0, y1, top: begins); continue } // (past the mark the same line)
            if let a { bar(x, a, y0, at, top: begins, foot: true) }
            if let b { bar(x, b, at, y1, top: true) }
        }
        // (no dots under the mark: it stands on whatever the sheet is made of)
        for y in stride(from: 3.0, through: height - 5, by: 12)
            where abs(y + 2.5 - at) > 15 && (y < at ? above : below) == .walk
        {
            c.fill(
                Path(ellipseIn: CGRect(x: Rail.middle - 2.5, y: y, width: 5, height: 5)),
                with: .color(Palette.walk.opacity(0.45))
            )
        }
    }
}

/// A ring, or a disc, on the strip. Nothing of the strip lies under it.
struct RailRing {
    var size = CGSize(width: 18, height: 18)
    /// How far its middle is from the rail's.
    var x = 0.0
    var edge: Color?
    var width = 3.0
    var dash: [CGFloat] = []
    /// What it is filled with; nothing: the sheet is seen.
    var ground: Color?
    /// Without its filling where the step is aside: a line of its colour, as the strip is.
    var opens = false
    var symbol: String?

    /// Where a ride is left: white, in the ride's colour.
    static func stop(_ color: Color) -> RailRing {
        RailRing(edge: color, ground: .white, opens: true)
    }
    /// Where it is boarded: with the vehicle in it.
    static func ride(_ color: Color, _ symbol: String) -> RailRing {
        RailRing(
            size: CGSize(width: 28, height: 28),
            edge: color,
            ground: .white,
            opens: true,
            symbol: symbol
        )
    }
    /// A small dot on the line, for a stop on the way.
    static func dot(_ size: Double) -> RailRing {
        RailRing(size: CGSize(width: size, height: size), ground: .white)
    }

    private func filling(_ own: Double) -> Double {
        opens ? max(0, (own - RailFade.aside) / (1 - RailFade.aside)) : 1
    }

    /// The sign in it.
    @ViewBuilder func sign(_ own: Double) -> some View {
        if let symbol {
            Image(systemName: symbol).font(.system(size: 12, weight: opens ? .medium : .semibold))
                .foregroundStyle(filling(own) < 0.5 ? Palette.ink : opens ? Color(hex: 0x212121) : Palette.onAccent)
                .accessibilityHidden(true)
        }
    }

    func draw(_ context: GraphicsContext, at y: Double, _ own: Double, _ faint: Double) {
        var c = context
        let r = CGRect(
            x: Rail.middle + x - size.width / 2,
            y: y - size.height / 2,
            width: size.width,
            height: size.height
        )
        func shape(_ inset: Double) -> Path {
            Path(
                roundedRect: r.insetBy(dx: inset, dy: inset),
                cornerRadius: min(r.width, r.height) / 2 - inset,
                style: .circular
            )
        }
        c.blendMode = .destinationOut
        c.fill(shape(0), with: .color(.black))
        // (added to the hole: no light line where the two edges meet)
        c.blendMode = .plusLighter
        if let ground { c.fill(
            shape(edge == nil || !dash.isEmpty ? 0 : width),
            with: .color(ground.opacity(filling(own)))
        ) }
        guard let edge else { return }
        if !dash.isEmpty { c.blendMode = .normal }
        c.opacity = faint
        c.stroke(shape(width / 2), with: .color(edge), style: StrokeStyle(lineWidth: width, dash: dash))
    }
}

/// The time at a stop, and under it how late.
struct RailTime: View {
    var clock = ""
    var late = 0
    var strong = true

    init(_ time: SheetTime?, strong: Bool = true) {
        (clock, late, self.strong) = (
            time?.clock ?? "",
            time?.late ?? 0,
            strong
        )
    }
    init(clock: String, strong: Bool = false) {
        (self.clock, self.strong) = (clock, strong)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: clock).font(.subheadline.weight(strong ? .semibold : .regular).monospacedDigit())
                .foregroundStyle(strong ? .primary : .secondary)
                .contentTransition(.numericText())
            DelayText(minutes: late).font(.caption)
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}
