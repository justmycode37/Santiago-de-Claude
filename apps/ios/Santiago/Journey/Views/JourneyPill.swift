import SwiftUI

/// The bar at the top while a trip is under way (index.html `#jPill`): back, when it leaves, the trip as a slim line in the colours of
/// its rides with your place on it, and when it arrives. On glass, where the trip's card was.
///
///     JourneyPill(line: line, at: line.time(at: tracking.share), onBack: { … }, onOpen: { … })
struct JourneyPill: View {
    let line: TripLine
    /// Where you are, as a time on the trip (Unix seconds).
    let at: Double
    let onBack: () -> Void
    let onOpen: () -> Void

    @Environment(\.accessibilityReduceMotion) private var still

    /// (in steps of ten seconds: the ball moves less than a point in one, and nothing is drawn for less)
    private var shownAt: Double { at >= line.arrival ? at : (at / 10).rounded(.down) * 10 }

    var body: some View {
        HStack(spacing: 2) {
            Button(action: onBack) {
                Image(systemName: "chevron.backward").font(.system(size: 18, weight: .medium)).foregroundStyle(.primary)
                    .frame(
                        width: 44,
                        height: 44
                    ).contentShape(Circle())
            }
            .buttonStyle(PressFade())
            .accessibilityLabel("Back")
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    time(line.departure)
                    TripLineView(line: line, at: shownAt).frame(height: 40).animation(
                        still ? nil : .smooth,
                        value: shownAt
                    )
                    HStack(alignment: .firstTextBaseline, spacing: 3) {
                        time(line.arrival)
                        if line
                            .late >
                            0
                        {
                            Text(verbatim: SwissTime.shortDelay(line.late)).font(.caption.bold().monospacedDigit())
                                .fixedSize()
                        }
                    }
                    .foregroundStyle(line.late > 0 ? Palette.alert : .primary)
                }
                .frame(height: 54)
                .contentShape(Rectangle())
            }
            .buttonStyle(PressFade())
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(Text("Departure \(clock(line.departure)), arrival \(clock(line.arrival))"))
            .accessibilityValue(Text(verbatim: spoken))
            .accessibilityHint("Shows the whole journey")
        }
        .padding(.leading, 5)
        .padding(.trailing, 18)
        .glassEffect(.regular, in: .rect(cornerRadius: 27))
        .dynamicTypeSize(...DynamicTypeSize.xxLarge) // (one line; the times are large in the sheet as well)
    }

    /// How late it is, and its lines.
    private var spoken: String {
        ((line.late > 0 ? [String(localized: "\(line.late) minutes late")] : []) + line.parts
            .compactMap { $0.line?.label }).joined(separator: ", ")
    }
    private func clock(_ t: Double) -> String {
        SwissTime.clock(UInt32(max(0, t)))
    }
    private func time(_ t: Double) -> some View {
        Text(verbatim: clock(t)).font(.callout.bold().monospacedDigit()).fixedSize().contentTransition(.numericText())
    }
}

/// The slim line: rides in their colours with their names over them, dots for the ways between, what lies behind you pale.
private struct TripLineView: View, Animatable {
    let line: TripLine
    var at: Double
    var animatableData: Double { get { at } set { at = newValue } }

    @Environment(\.layoutDirection) private var direction

    private static let pad: CGFloat = 5, y: CGFloat = 27

    var body: some View {
        Canvas { screen, size in
            // (from right to left the line is mirrored, its names are not)
            let isMirrored = direction == .rightToLeft
            var context = screen
            if isMirrored { context.translateBy(x: size.width, y: 0); context.scaleBy(x: -1, y: 1) }
            let spans = line.spans(width: max(0, size.width - Self.pad * 2)), here = Self.pad + line.place(
                of: at,
                in: spans
            )
            draw(spans, clip: CGRect(x: here, y: 0, width: size.width, height: size.height), opacity: 1, context)
            draw(spans, clip: CGRect(x: 0, y: 0, width: here, height: size.height), opacity: 0.35, context)
            for (p, s) in zip(line.parts, spans) {
                guard let l = p.line else { continue }
                let name = screen
                    .resolve(Text(verbatim: l.label).font(.caption2.weight(.semibold)).foregroundStyle(.primary))
                guard name.measure(in: size).width <= s.to - s.from + 8 else { continue }
                var c = screen
                c.opacity = at >= p.end ? 0.35 : 1
                let middle = Self.pad + (s.from + s.to) / 2
                c.draw(name, at: CGPoint(x: isMirrored ? size.width - middle : middle, y: 11))
            }
            if at > line.departure, at < line.arrival {
                func ball(_ r: CGFloat) -> Path {
                    Path(ellipseIn: CGRect(
                        x: here - r,
                        y: Self.y - r,
                        width: r * 2,
                        height: r * 2
                    ))
                }
                context.fill(ball(10), with: .color(Palette.accent.opacity(0.22)))
                context.fill(ball(6.5), with: .color(.white))
                context.fill(ball(4.5), with: .color(Palette.accent))
            }
        }
    }

    private func draw(_ spans: [TripLine.Span], clip: CGRect, opacity: Double, _ context: GraphicsContext) {
        var c = context
        c.opacity = opacity
        c.clip(to: Path(clip))
        for (n, (part, s)) in zip(line.parts, spans).enumerated() {
            let a = Self.pad + s.from, b = Self.pad + s.to
            if let l = part.line {
                var p = Path()
                p.move(to: CGPoint(x: n == 0 ? a : a + 3, y: Self.y))
                p.addLine(to: CGPoint(x: max(a + 3, n == line.parts.count - 1 ? b : b - 3), y: Self.y))
                c.stroke(
                    p,
                    with: .color(LineColors.color(for: l).stroke),
                    style: StrokeStyle(lineWidth: 6, lineCap: .round)
                )
            } else {
                let from = a + 5, to = b - 5, count = max(1, Int(max(0, to - from) / 8) + 1),
                    first = (from + to) / 2 - CGFloat(count - 1) * 4
                for k in 0 ..< count {
                    c.fill(
                        Path(ellipseIn: CGRect(x: first + CGFloat(k) * 8 - 2, y: Self.y - 2, width: 4, height: 4)),
                        with: .color(.secondary)
                    )
                }
            }
        }
    }
}
