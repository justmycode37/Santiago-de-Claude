import SwiftUI

/// What floats over the map while a journey is followed, in the slot at the top (App/TopBar.swift): the trip on one line of glass with its
/// departure and arrival, and a dot where they are (the web's `#jPill`). On another screen it says what to do now too, and a tap leads back.
struct TripPill: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking

    private var isOpen: Bool { if case .tracking? = app.path.last { return true }; return false }

    var body: some View {
        if let trip = tracking.trip {
            HStack(spacing: 0) {
                if isOpen {
                    Button { app.path.removeLast() } label: {
                        Image(systemName: "chevron.left").font(.system(size: 17, weight: .medium)).frame(width: 40, height: RoundGlassButton.size).contentShape(Rectangle())
                    }
                    .buttonStyle(PressFade())
                    .accessibilityLabel("Back")
                }
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 8) {
                            Text(verbatim: Guidance.clock(trip.start))
                            TripBarView(trip: trip, share: tracking.share, isUnderWay: tracking.now > trip.start || tracking.isByPosition)
                            Text(verbatim: Guidance.clock(trip.end)).contentTransition(.numericText())
                        }
                        .font(.subheadline.weight(.semibold).monospacedDigit())
                        .frame(height: RoundGlassButton.size)
                        if !isOpen, let g = tracking.guidance {
                            Text(verbatim: ([g.title] + g.details.prefix(1)).joined(separator: " · "))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(g.isAlarm ? Palette.alert : .primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                                .padding(.bottom, 12)
                        }
                    }
                    .padding(.leading, isOpen ? 0 : 16)
                    .padding(.trailing, 16)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressFade())
                .accessibilityLabel(Text(verbatim: said(trip)))
                .accessibilityHint("Shows the whole journey")
            }
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: RoundGlassButton.size / 2))
            // (it has to leave the map room; the sheet says the same in words of any size)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
        }
    }

    private func said(_ trip: JourneyTimeline) -> String {
        [isOpen ? nil : tracking.guidance?.spoken, "\(Guidance.clock(trip.start))–\(Guidance.clock(trip.end))", trip.destination].compactMap { $0 }.joined(separator: " · ")
    }

    private func open() {
        guard let id = tracking.journeyID else { return }
        if isOpen { app.detent = app.detent == .large ? .peek : .large } else { app.open(.tracking(id)) }
    }
}

/// The trip on one line, the part behind them faded, a dot where they are.
struct TripBarView: View {
    let trip: JourneyTimeline
    let share: Double
    let isUnderWay: Bool

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Canvas { context, size in
            let bar = TripBar(trip, width: size.width), y = size.height - 10, here = share <= 0 ? 0 : share >= 1 ? size.width : bar.x(at: share)
            for (isDone, clip) in [(true, CGRect(x: 0, y: 0, width: here, height: size.height)), (false, CGRect(x: here, y: 0, width: max(0, size.width - here), height: size.height))] {
                var c = context
                c.clip(to: Path(clip))
                c.opacity = isDone ? 0.32 : 1
                draw(bar, y, c)
            }
            guard isUnderWay, share > 0, share < 1 else { return }
            let blue = GraphicsContext.Shading.color(Palette.accentInk)
            context.fill(Path(ellipseIn: CGRect(x: here - 9, y: y - 9, width: 18, height: 18)), with: .color(Palette.accentInk.opacity(0.2)))
            context.fill(Path(ellipseIn: CGRect(x: here - 6, y: y - 6, width: 12, height: 12)), with: .color(.white))
            context.fill(Path(ellipseIn: CGRect(x: here - 4, y: y - 4, width: 8, height: 8)), with: blue)
        }
        .frame(height: 38)
        .padding(.horizontal, -TripBar.pad)
        .accessibilityElement()
        .accessibilityLabel("Along the journey")
        .accessibilityValue(Text(verbatim: "\(Int(share * 100)) %"))
    }

    private func draw(_ bar: TripBar, _ y: Double, _ c: GraphicsContext) {
        let ink = GraphicsContext.Shading.color(.secondary)
        func dot(_ x: Double, _ r: Double) { c.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r)), with: ink) }
        for (i, p) in bar.parts.enumerated() {
            let isFirst = i == 0, isLast = i == bar.parts.count - 1
            guard let line = p.line else {
                let a = p.x0 + (isFirst ? 10 : 6), b = p.x1 - (isLast ? 10 : 6), n = max(1, Int(max(0, b - a) / 6) + 1), from = (a + b) / 2 - Double(n - 1) * 3
                for k in 0..<n { dot(from + Double(k) * 6, 1.4) }
                continue
            }
            let a = isFirst ? p.x0 : p.x0 + 4, b = max(a, isLast ? p.x1 : p.x1 - 4)
            var way = Path()
            way.move(to: CGPoint(x: a, y: y))
            way.addLine(to: CGPoint(x: b, y: y))
            c.stroke(way, with: .color(LineColors.color(for: line).stroke), style: StrokeStyle(lineWidth: 6, lineCap: .round))
            let name = c.resolve(Text(verbatim: line.label).font(.caption2.weight(.semibold)).foregroundStyle(.secondary))
            if name.measure(in: CGSize(width: 200, height: 30)).width <= p.x1 - p.x0 + 8 { c.draw(name, at: CGPoint(x: (p.x0 + p.x1) / 2, y: y - 9), anchor: .bottom) }
        }
        if let first = bar.parts.first, let last = bar.parts.last { dot(first.x0, 3.5); dot(last.x1, 3.5) }
    }
}

/// What the app asks on the way, under the bar: whether the via was reached, and another way when they are on another vehicle.
struct TripQuestions: View {
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        Group {
            if let q = tracking.question {
                AskCard(title: Text("Have you been to \(q.via)?"), detail: nil, yes: Text("Yes"), no: Text("No")) { tracking.answerVia($0) }
            } else if let o = tracking.offer {
                AskCard(title: Text(verbatim: o.title), detail: Text(verbatim: o.body), yes: Text(verbatim: o.accept), no: Text("No, keep the route")) {
                    if $0 { tracking.takeOffer() } else { tracking.keepRoute() }
                }
            }
        }
        .frame(maxWidth: 480)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(.snappy(duration: 0.3), value: tracking.question?.id)
        .animation(.snappy(duration: 0.3), value: tracking.offer)
    }
}

/// A question over the map with its two answers.
struct AskCard: View {
    let title: Text
    let detail: Text?
    let yes: Text
    let no: Text
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                title.font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                if let detail { detail.font(.body).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            .accessibilityElement(children: .combine)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(spacing: 8) { buttons }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder private var buttons: some View {
        Button { answer(false) } label: { no.lineLimit(1).frame(maxWidth: .infinity) }.buttonStyle(.wide)
        Button { answer(true) } label: { yes.lineLimit(1).frame(maxWidth: .infinity) }.mainButton()
    }
}

extension View {
    /// A plain button that floats at the foot of a sheet, beside the filled one.
    func floating() -> some View { buttonStyle(.glass).buttonBorderShape(.capsule).controlSize(.large) }
}

/// The plain button beside the filled one: a word on a grey capsule.
struct WideButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.medium))
            .foregroundStyle(.primary)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .frame(minHeight: 50)
            .background(.fill.tertiary, in: Capsule())
            .contentShape(Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

extension ButtonStyle where Self == WideButtonStyle {
    static var wide: WideButtonStyle { WideButtonStyle() }
}
