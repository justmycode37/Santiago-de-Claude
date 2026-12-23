import SwiftUI

/// What floats over the map at the top of the screen (Santiago's layout, docs/design.md): the trip's card while journeys or a
/// journey are open, and beside it the round buttons. The sheet stops below the card.
struct TopBar: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.accessibilityReduceMotion) private var still
    /// The lower edges of the trip's card and of the bar under way, each while it is up (one goes while the other comes).
    @State private var card: CGFloat = 0
    @State private var pill: CGFloat = 0

    private var following: (plan: TripPlan, line: TripLine)? {
        guard case .tracking = app.path.last, let plan = tracking.plan, let line = TripLine(plan) else { return nil }
        return (plan, line)
    }

    var body: some View {
        let following = following
        HStack(alignment: .top, spacing: 10) {
            ZStack(alignment: .top) {
                if app.showsTrip {
                    TripCard()
                        .opacity(app.menuOpen ? 0.2 : 1) // (glass on glass is not readable)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { card = $0 }
                        .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
                } else if let following {
                    FollowedTrip(plan: following.plan, line: following.line)
                        .opacity(app.menuOpen ? 0.2 : 1)
                        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { pill = $0 }
                        .transition(still ? .opacity : .move(edge: .top).combined(with: .opacity))
                } else {
                    SearchAreaButton().padding(.top, 4)
                }
            }
            .frame(maxWidth: .infinity)
            // (the fan is wider than its buttons: it goes over what is beside it)
            MapControls().fixedSize().frame(width: RoundGlassButton.size, alignment: .topTrailing)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .animation(.smooth(duration: 0.35), value: app.path.last)
        .onChange(of: app.showsTrip ? card : following != nil ? pill : 0, initial: true) { _, edge in app.topCard = edge }
        .background { if app.menuOpen { closer } }
    }

    /// While the fan is open a tap beside it closes it.
    private var closer: some View {
        Color.clear.contentShape(Rectangle())
            .frame(width: 4000, height: 4000)
            .onTapGesture { withAnimation(still ? .easeOut(duration: 0.15) : .bouncy(duration: 0.35, extraBounce: 0.05)) { app.menuOpen = false } }
            .accessibilityHidden(true)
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
            if case .tracking = app.path.last { app.path.removeLast() }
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
