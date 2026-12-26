import SwiftUI

/// What stands at the top of the screen while a journey is followed (App/Shell/TopBar.swift): the trip on one line (`JourneyPill`). Over its
/// guide the arrow goes back, and its times and its line are used as on the web; from anywhere else a tap leads to the guide.
struct TripPill: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(LiveVehiclesStore.self) private var vehicles

    private func use(_ trip: JourneyTimeline) -> JourneyPill.Use {
        guard app.isGuiding(tracking) else { return .opens { app.showGuide(tracking.journeyID ?? trip.journey.id) } }
        return .parts(trip, onTime: { app.tripSheet = $0 ? .arrival : .departure }, onLine: { tracking.tapped($0) })
    }

    var body: some View {
        if let trip = tracking.trip {
            let line = TripLine(trip)
            JourneyPill(line: line, at: tracking.now > trip.start || tracking.isByPosition ? line.time(at: tracking.share) : line.departure,
                        isByPosition: tracking.isByPosition,
                        followed: vehicles.ride.flatMap { r in trip.lineRides.firstIndex { trip.vehicle(ofRide: trip.steps[$0].ride!, now: tracking.now) == r.key } },
                        onBack: app.path.isEmpty ? nil : { if !app.path.isEmpty { app.path.removeLast() } }, use: use(trip))
        }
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
                            detail: !reminders.isDenied && reminders.rules.hasStopAhead(now: tracking.now) ? Text("You will still be told before your stop.") : nil,
                            yes: Text("Search again"), no: Text("End"), answer: answer)
                } else {
                    AskCard(title: Text("Go on with your journey to \(to)?"), detail: from.isSenders || k.plan != nil ? Text("The app was closed on the way.") : Text("The app was closed on the way. The journey starts again from \(JourneyEnd.shown(from.title))."),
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
        .glassEffect(.regular, in: .rect(cornerRadius: 28, style: .circular))
        .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
    }

    @ViewBuilder private var buttons: some View {
        Button { answer(false) } label: { no.multilineTextAlignment(.center).frame(maxWidth: .infinity) }.buttonStyle(.wide)
        Button { answer(true) } label: { yes.multilineTextAlignment(.center).frame(maxWidth: .infinity) }.mainButton()
    }
}

/// The plain button beside the filled one: a word on a grey capsule.
struct WideButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.felt().buttonStyle(WideLook()) }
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
            .background(.fill.tertiary, in: Capsule(style: .circular))
            .contentShape(Capsule(style: .circular))
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.4)
    }
}

extension PrimitiveButtonStyle where Self == WideButtonStyle {
    static var wide: WideButtonStyle { WideButtonStyle() }
}
