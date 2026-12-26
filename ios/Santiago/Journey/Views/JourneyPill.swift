import SwiftUI

/// The bar at the top while a trip is under way (index.html `#jPill`): back, when it leaves, the trip as a slim line in the colours of
/// its rides with your place on it, and when it arrives. A card where the trip's own was. Over the guide a time opens the time picker, and the line shows
/// the step that is tapped, or goes along with the ride (`TripLine.controls`).
///
///     JourneyPill(line: line, at: line.time(at: tracking.share), isByPosition: tracking.isByPosition, onBack: { … }, use: .opens { … })
struct JourneyPill: View {
    let line: TripLine
    /// Where you are, as a time on the trip (Unix seconds), and whether GPS says so.
    let at: Double, isByPosition: Bool
    /// The ride whose vehicle the map goes along with, counted from the first (0): its line is thicker.
    var followed: Int?
    /// nil: there is nothing to go back to.
    let onBack: (() -> Void)?
    let use: Use

    enum Use {
        /// Away from the guide all of it leads there.
        case opens(() -> Void)
        /// Over it: a time (whether that of the arrival), and what a tap on the line means.
        case parts(JourneyTimeline, onTime: (Bool) -> Void, onLine: (TripLine.Control.Use) -> Void)
    }

    @Environment(\.accessibilityReduceMotion) private var still

    /// (in steps of ten seconds: the ball moves less than a point in one, and nothing is drawn for less)
    private var shownAt: Double { at >= line.arrival ? at : (at / 10).rounded(.down) * 10 }

    var body: some View {
        HStack(spacing: 8) {
            if let onBack {
                Button(action: onBack) { Icon(WebIcon.Bar.back, size: 19).frame(width: 44, height: 44).contentShape(Circle()) }
                    .buttonStyle(PressGround(radius: 22))
                    .accessibilityLabel("Back")
                    .padding(.trailing, 4)
            }
            switch use {
            case .opens(let open):
                Button(action: open) {
                    HStack(spacing: 8) { time(line.departure); picture; time(line.arrival).foregroundStyle(arrivalInk) }.contentShape(Rectangle())
                }
                .buttonStyle(PressFade())
                .accessibilityElement(children: .ignore)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel(Text("Departure \(clock(line.departure)), arrival \(clock(line.arrival))"))
                .accessibilityValue(Text(verbatim: spoken))
                .accessibilityHint("Shows the whole journey")
            case .parts(let trip, let onTime, let onLine):
                Button { onTime(false) } label: { time(line.departure).contentShape(Rectangle()) }
                    .buttonStyle(PressGround(radius: 15, insets: Self.timeInsets))
                    .accessibilityLabel(Text("Leave \(clock(line.departure))"))
                    .accessibilityHint("Choose travel time")
                picture.accessibilityHidden(true).overlay { TripLineControls(line: line, trip: trip, at: at, followed: followed, onUse: onLine) }
                Button { onTime(true) } label: { time(line.arrival).foregroundStyle(arrivalInk).contentShape(Rectangle()) }
                    .buttonStyle(PressGround(radius: 15, insets: Self.timeInsets))
                    .accessibilityLabel(Text("Arrive \(clock(line.arrival))"))
                    .accessibilityValue(Text(verbatim: late ?? ""))
                    .accessibilityHint("Choose travel time")
            }
        }
        .frame(height: 54)
        .foregroundStyle(Palette.barText)
        .padding(.leading, onBack == nil ? 13 : 5)
        .padding(.trailing, 5)
        .surface(Palette.sheetBg, in: RoundedRectangle(cornerRadius: 18, style: .circular), shadow: Self.shadow)
        .dynamicTypeSize(...DynamicTypeSize.xxLarge) // (one line; the times are large in the sheet as well)
    }

    /// 0 8px 30px rgba(0,0,0,.18), 0 0 0 .5px var(--hair)
    private static let shadow = WebShadow(light: [drop, .init(x: 0, y: 0, blur: 0, spread: 0.5, color: 0x3C3C43, opacity: 0.12)],
                                          dark: [drop, .init(x: 0, y: 0, blur: 0, spread: 0.5, color: 0xFFFFFF, opacity: 0.1)])
    private static let drop = WebShadow.Layer(x: 0, y: 8, blur: 30, spread: 0, color: 0x000000, opacity: 0.18)

    /// `.j-time::before`: what is pressed is a little wider than the time, and lower than the bar.
    private static let timeInsets = EdgeInsets(top: 12, leading: -5, bottom: 12, trailing: -5)

    private var picture: some View {
        TripLineView(line: line, at: shownAt, isByPosition: isByPosition, followed: followed).animation(still ? nil : .smooth, value: shownAt)
    }
    private var arrivalInk: Color { line.late > 0 ? Palette.alert : Palette.barText }

    private var late: String? { line.late > 0 ? String(localized: "\(line.late) minutes late") : nil }
    /// How late it is, and its lines.
    private var spoken: String { ([late].compactMap { $0 } + line.parts.compactMap { $0.line?.label }).joined(separator: ", ") }
    private func clock(_ t: Double) -> String { SwissTime.clock(UInt32(max(0, t))) }
    private func time(_ t: Double) -> some View {
        Text(verbatim: clock(t)).type(17, 600, tracking: -0.17).monospacedDigit().fixedSize().contentTransition(.numericText()).padding(.horizontal, 4)
            .frame(minWidth: 44, maxHeight: .infinity)
    }
}

/// What is pressed gets a ground (`:active`).
private struct PressGround: ButtonStyle {
    let radius: CGFloat
    var insets = EdgeInsets()

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.background { if configuration.isPressed { RoundedRectangle(cornerRadius: radius, style: .circular).fill(Palette.pressed).padding(insets) } }
    }
}

/// The stretches of the line, each a button of its own, as wide as a finger where there is room.
private struct TripLineControls: View {
    let line: TripLine, trip: JourneyTimeline, at: Double, followed: Int?
    let onUse: (TripLine.Control.Use) -> Void

    var body: some View {
        GeometryReader { g in
            let controls = line.controls(on: trip, in: line.art(width: g.size.width).spans, width: g.size.width, at: at, followed: followed)
            HStack(spacing: 0) {
                ForEach(controls.indices, id: \.self) { n in
                    let c = controls[n]
                    Button { onUse(c.use) } label: { Color.clear.contentShape(Rectangle()) }
                        .buttonStyle(.plain)
                        .frame(width: c.to - c.from)
                        .accessibilityLabel(Text(verbatim: said(c.use)))
                        .accessibilityHint(hint(c.use))
                        .accessibilityAddTraits(isFollowed(c.use) ? .isSelected : [])
                }
            }
        }
    }

    private func isFollowed(_ use: TripLine.Control.Use) -> Bool { if case .ride(let i) = use, let followed { trip.lineRides[followed] == i } else { false } }
    private func hint(_ use: TripLine.Control.Use) -> Text { if case .step = use { Text("Show on the map") } else { Text(verbatim: "") } }
    private func said(_ use: TripLine.Control.Use) -> String {
        switch use {
        case .ride(let i):
            let r = trip.rides[trip.steps[i].ride!]
            return String(localized: "Follow \(r.line.label) to \(r.headsign) on the map")
        case .step(let i):
            let st = trip.steps[i]
            switch st.kind {
            case .walk, .change: return String(localized: "Walk to \(trip.walkTarget(i).text)")
            case .ride: return String(localized: "\(trip.rides[st.ride!].line.label) to \(trip.rides[st.ride!].headsign)")
            case .arrive: return String(localized: "Arrive at \(JourneyEnd.shown(trip.destination))")
            }
        }
    }
}

/// The slim line: rides in their colours with their names over them and a round end at each stop, dots for the ways between, what lies behind you pale.
private struct TripLineView: View, Animatable {
    let line: TripLine
    var at: Double
    let isByPosition: Bool, followed: Int?
    var animatableData: Double { get { at } set { at = newValue } }

    @Environment(\.layoutDirection) private var direction
    @ScaledMetric(relativeTo: .body) private var unit = 1.0

    /// The line's height, that of the names' baseline, and how far the traveller's dot reaches past the ends (a canvas cuts off what is outside).
    private static let y: CGFloat = 33, nameY: CGFloat = 21, over: CGFloat = 10, pale = 0.32

    var body: some View {
        Canvas { screen, size in
            // (from right to left the line is mirrored, its names are not)
            let isMirrored = direction == .rightToLeft, width = max(0, size.width - Self.over * 2)
            var context = screen
            if isMirrored { context.translateBy(x: size.width, y: 0); context.scaleBy(x: -1, y: 1) }
            context.translateBy(x: Self.over, y: 0)
            let art = line.art(width: width), here = line.here(at: at, in: art, width: width)
            draw(art, clip: CGRect(x: -Self.over, y: 0, width: here + Self.over, height: size.height), opacity: Self.pale, context)
            draw(art, clip: CGRect(x: here, y: 0, width: max(0, width + Self.over - here), height: size.height), opacity: 1, context)
            for (p, s) in zip(line.parts, art.spans) {
                guard let l = p.line else { continue }
                let name = screen.resolve(Text(verbatim: l.label).font(.web(13 * unit, 700)).tracking(0.13 * unit).foregroundStyle(Palette.barText))
                guard name.measure(in: size).width <= s.to - s.from + 8 else { continue }
                var c = screen
                c.opacity = at >= p.end ? Self.pale : 1
                let middle = Self.over + (s.from + s.to) / 2
                c.draw(name, at: CGPoint(x: isMirrored ? size.width - middle : middle, y: Self.nameY - name.firstBaseline(in: size)), anchor: .top)
            }
            if line.showsTraveller(at: at, isByPosition: isByPosition) {
                context.fill(ring(here, 9), with: .color(Palette.you.opacity(0.18)))
                context.fill(ring(here, 5), with: .color(Palette.you))
                context.stroke(ring(here, 5), with: .color(Palette.barBg), lineWidth: 2.5)
            }
        }
        .padding(.horizontal, -Self.over)
    }

    private func ring(_ x: CGFloat, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: x - r, y: Self.y - r, width: r * 2, height: r * 2)) }

    private func draw(_ art: TripLine.Art, clip: CGRect, opacity: Double, _ context: GraphicsContext) {
        var c = context
        c.opacity = opacity
        c.clip(to: Path(clip))
        // (one picture made pale: where a stop lies on its line that does not show through)
        c.drawLayer { c in
            for (n, r) in art.rides.enumerated() {
                guard let l = line.parts[r.part].line else { continue }
                let p = Path { $0.move(to: CGPoint(x: r.from, y: Self.y)); $0.addLine(to: CGPoint(x: r.to, y: Self.y)) }
                c.stroke(p, with: .color(LineColors.color(for: l).stroke), style: StrokeStyle(lineWidth: n == followed ? 7 : 5, lineCap: .round))
            }
            for x in art.stops { c.fill(ring(x, 4.2), with: .color(Palette.barText)) }
            for x in art.dots { c.fill(ring(x, 2.5), with: .color(Palette.barText)) }
            if let start = art.spans.first { c.stroke(ring(start.from, 3.6), with: .color(Palette.barText), lineWidth: 2) }
        }
    }
}
