import SwiftUI

/// What floats over the map while a journey is followed, in the slot at the top (Map/MapTopBar.swift): the trip on one line of glass
/// (`JourneyPill`). It is there while the journey's own sheet is open; everywhere else the strip says how it goes.
struct TripPill: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        if let trip = tracking.trip {
            let line = TripLine(trip)
            JourneyPill(
                line: line,
                at: tracking.now > trip.start || tracking.isByPosition ? line.time(at: tracking.share) : line.departure,
                onBack: { if !app.mapPath.isEmpty { app.paths[.map].removeLast() } },
                onOpen: { app.detent = app.detent == .large ? .peek : .large }
            )
        }
    }
}

/// What the app asks on the way, under the bar: whether the via was reached, and another way when they are on another vehicle.
struct TripQuestions: View {
    @Environment(TrackingStore.self) private var tracking
    @Environment(ReminderCenter.self) private var reminders

    private func answer(_ goesOn: Bool) {
        if goesOn { tracking.resume() } else { tracking.forget() }
    }

    var body: some View {
        Group {
            if let k = tracking.leftOff {
                let to = JourneyEnd.shown(k.journey.to.title), from = k.journey.from
                if tracking.isGone {
                    AskCard(title: Text("Your journey to \(to) was not found again"),
                            detail: !reminders.isDenied && reminders.rules
                                .hasStopAhead(now: tracking.now) ? Text("You will still be told before your stop.") :
                                nil,
                            yes: Text("Search again"), no: Text("End"), answer: answer)
                } else {
                    AskCard(
                        title: Text("Go on with your journey to \(to)?"),
                        detail: from.isSenders || k
                            .plan != nil ? Text("The app was closed on the way.") :
                            Text(
                                "The app was closed on the way. The journey starts again from \(JourneyEnd.shown(from.title))."
                            ),
                        yes: Text("Go on"),
                        no: Text("End"),
                        answer: answer
                    )
                }
            } else if let q = tracking.question {
                AskCard(title: Text("Have you been to \(q.via)?"), detail: nil, yes: Text("Yes"), no: Text("No")) {
                    tracking.answerVia($0)
                }
            } else if let o = tracking.offer {
                AskCard(
                    title: Text(verbatim: o.title),
                    detail: Text(verbatim: o.body),
                    yes: Text(verbatim: o.accept),
                    no: Text("No, keep the route")
                ) {
                    if $0 { tracking.takeOffer() } else { tracking.keepRoute() }
                }
            }
        }
        .frame(maxWidth: 480)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(.snappy(duration: 0.3), value: tracking.question?.id)
        .animation(.snappy(duration: 0.3), value: tracking.offer)
        .animation(.snappy(duration: 0.3), value: tracking.leftOff)
    }
}

/// A question over the map with its two answers.
struct AskCard: View {
    let title: Text
    let detail: Text?
    let yes: Text
    let no: Text
    let answer: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                title.font(.title3.bold()).fixedSize(horizontal: false, vertical: true)
                if let detail { detail.font(.body).foregroundStyle(.secondary).fixedSize(
                    horizontal: false,
                    vertical: true
                ) }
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
        .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder private var buttons: some View {
        Button { answer(false) } label: { no.multilineTextAlignment(.center).frame(maxWidth: .infinity) }
            .buttonStyle(.wide)
        Button { answer(true) } label: { yes.multilineTextAlignment(.center).frame(maxWidth: .infinity) }.mainButton()
    }
}

extension View {
    /// A plain button that floats at the foot of a sheet, beside the filled one.
    /// - Parameter isLarge: as high as the filled one; else a small one over the map or a card
    func floating(isLarge: Bool = true) -> some View {
        modifier(Floating(isLarge: isLarge))
    }

    /// The same around a single symbol, 30 pt wide and high.
    func floatingRound() -> some View {
        modifier(Floating(isLarge: false, isRound: true))
    }
}

private struct Floating: ViewModifier {
    let isLarge: Bool
    var isRound = false
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.controlSize) private var around

    func body(content: Content) -> some View {
        // (the system's style has no place for an outline within its glass)
        if contrast == .increased { content.buttonStyle(OutlinedGlass(
            height: isLarge ? 50 : isRound ? 44 : 40,
            side: isRound ? 7 : 14
        )) } else {
            content.buttonStyle(.feltGlass).buttonBorderShape(isRound ? .circle : .capsule)
                .controlSize(isLarge ? .large : around)
        }
    }
}

private struct OutlinedGlass: PrimitiveButtonStyle {
    let height: CGFloat
    /// Beside the words.
    let side: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        configuration.felt().buttonStyle(Look(height: height, side: side))
    }

    private struct Look: ButtonStyle {
        let height: CGFloat, side: CGFloat
        @Environment(\.isEnabled) private var isEnabled

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .padding(.horizontal, side).padding(.vertical, 6)
                .frame(minHeight: height)
                .opacity(isEnabled ? 1 : 0.4)
                .contentShape(Capsule())
                .contrastEdge(Capsule())
                .glassEffect(.regular.interactive(), in: .capsule)
        }
    }
}

/// The plain button beside the filled one: a word on a grey capsule.
struct WideButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.felt().buttonStyle(WideLook())
    }
}

private struct WideLook: ButtonStyle {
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

extension PrimitiveButtonStyle where Self == WideButtonStyle {
    static var wide: WideButtonStyle { WideButtonStyle() }
}
