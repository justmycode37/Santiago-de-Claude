import SwiftUI

/// What floats over the map at the top of the screen (Santiago's layout, docs/design.md): the trip's card while journeys or a
/// journey are open, the followed journey's bar and what the app asks on the way (Live/TripPill.swift), and beside it the round
/// buttons. The sheet stops below the card, and below the bar.
struct TopBar: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.accessibilityReduceMotion) private var still
    /// The lower edges of the trip's card and of the bar under way, each while it is up (one goes while the other comes), and how high
    /// the question under it is.
    @State private var card: CGFloat = 0
    @State private var pill: CGFloat = 0
    @State private var question: CGFloat = 0

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 8) {
                ZStack(alignment: .top) {
                    if app.showsTrip {
                        TripCard()
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { card = $0 }
                            .transition(slide)
                    } else if tracking.isTracking {
                        TripPill()
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { pill = $0 }
                            .transition(slide)
                    } else {
                        SearchAreaButton().padding(.top, 4)
                    }
                }
                if tracking.isTracking { TripQuestions().onGeometryChange(for: CGFloat.self) { $0.size.height } action: { question = $0 } }
            }
            .opacity(app.menuOpen ? 0.2 : 1) // (glass on glass is not readable)
            .frame(maxWidth: .infinity)
            // (the fan is wider than its buttons: it goes over what is beside it)
            MapControls().fixedSize().frame(width: RoundGlassButton.size, alignment: .topTrailing)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .animation(.smooth(duration: 0.35), value: app.path.last)
        .animation(.smooth(duration: 0.35), value: tracking.isTracking)
        .onChange(of: edge, initial: true) { _, y in app.topCard = y }
        .background { if app.menuOpen { closer } }
    }

    private var edge: CGFloat {
        let slot = app.showsTrip ? card : tracking.isTracking ? pill : 0
        return tracking.isTracking && question > 0 ? slot + 8 + question : slot
    }
    private var slide: AnyTransition { still ? .opacity : .move(edge: .top).combined(with: .opacity) }

    /// While the fan is open a tap beside it closes it.
    private var closer: some View {
        Color.clear.contentShape(Rectangle())
            .frame(width: 4000, height: 4000)
            .onTapGesture { withAnimation(still ? .easeOut(duration: 0.15) : .bouncy(duration: 0.35, extraBounce: 0.05)) { app.menuOpen = false } }
            .accessibilityHidden(true)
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
