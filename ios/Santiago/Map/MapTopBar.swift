import SwiftUI

/// What stands over the map at the top of the screen: the trip's card while journeys or a journey are open, under way the bar of the
/// trip, and at the end the map's round buttons. The sheet stops below the card.
struct MapTopBar: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.accessibilityReduceMotion) private var still
    /// The lower edges of the trip's card and of the bar under way, each while it is up (one goes while the other comes).
    @State private var card: CGFloat = 0
    @State private var pill: CGFloat = 0

    private var following: (plan: TripPlan, line: TripLine)? {
        guard case .tracking = app.mapPath.last, let plan = tracking.plan, let line = TripLine(plan) else { return nil }
        return (plan, line)
    }

    var body: some View {
        let following = following
        HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .top) {
                if app.showsTrip {
                    TripCard()
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { card = $0 }
                        .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
                } else if let following {
                    FollowedTrip(plan: following.plan, line: following.line)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { pill = $0 }
                        .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
                } else {
                    SearchAreaButton().padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
            MapControls()
        }
        .animation(.smooth(duration: 0.35), value: app.mapPath.last)
        .onChange(of: app.showsTrip ? card : following != nil ? pill : 0, initial: true) { _, edge in app.topCard = edge }
    }
}

/// The bar of the trip that is being followed. (A view of its own: where you are is read every second.)
private struct FollowedTrip: View {
    let plan: TripPlan
    let line: TripLine

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        JourneyPill(line: line, at: TripLine.time(of: tracking.place, on: plan, now: tracking.now)) {
            if case .tracking = app.mapPath.last { app.paths[.map].removeLast() }
        }
    }
}

/// The trip on glass over the map: where from, where to, when (`TripEditor`).
struct TripCard: View {
    var body: some View {
        TripEditor()
            .padding(.top, 6)
            .padding(.bottom, 2)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
            .dynamicTypeSize(...DynamicTypeSize.accessibility2) // (larger it would leave nothing of the map; the search it opens has every size)
    }
}
