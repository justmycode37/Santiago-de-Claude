import SwiftUI

/// What floats over the map while a journey is followed, in the slot at the top (Map/MapTopBar.swift): the trip on one line of glass
/// (`JourneyPill`). On another screen than the journey's it says what to do now too, and a tap leads back.
struct TripPill: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking

    private var isOpen: Bool { if case .tracking? = app.mapPath.last { return true }; return false }

    var body: some View {
        if let trip = tracking.trip {
            let line = TripLine(trip), g = isOpen ? nil : tracking.guidance
            JourneyPill(line: line, at: tracking.now > trip.start || tracking.isByPosition ? line.time(at: tracking.share) : line.departure,
                        says: g.map { Text(verbatim: ([$0.title] + $0.details.prefix(1)).joined(separator: " · ")).foregroundStyle($0.isAlarm ? Palette.alert : .primary) },
                        saysSpoken: g?.spoken, onBack: isOpen ? { app.paths[.map].removeLast() } : nil, onOpen: open)
        }
    }

    private func open() {
        guard let id = tracking.journeyID else { return }
        if isOpen { app.detent = app.detent == .large ? .peek : .large } else { app.open(.tracking(id)) }
    }
}

/// What the app asks on the way, under the bar: whether the via was reached, and another way when they are on another vehicle.
struct TripQuestions: View {
    @Environment(TrackingStore.self) private var tracking
    @Environment(ReminderCenter.self) private var reminders

    private func answer(_ goesOn: Bool) { if goesOn { tracking.resume() } else { tracking.forget() } }

    var body: some View {
        Group {
            if let k = tracking.leftOff {
                let to = JourneyEnd.shown(k.journey.to.title), from = k.journey.from
                if tracking.isGone {
                    AskCard(title: Text("Your journey to \(to) was not found again"),
                            detail: !reminders.isDenied && reminders.rules.hasStopAhead(now: tracking.now) ? Text("Only the alarm before your stop is left.") : nil,
                            yes: Text("Search again"), no: Text("End"), answer: answer)
                } else {
                    AskCard(title: Text("Go on with your journey to \(to)?"), detail: from.isSenders ? Text("The app was closed on the way.") : Text("The app was closed on the way. The journey starts again from \(JourneyEnd.shown(from.title))."),
                            yes: Text("Go on"), no: Text("End"), answer: answer)
                }
            } else if let q = tracking.question {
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
        .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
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
