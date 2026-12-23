import SwiftUI

/// What floats over the map at the top of the screen (Santiago's layout, docs/design.md): the trip's card while journeys or a
/// journey are open, the followed journey's bar and what the app asks on the way (Live/TripPill.swift), and beside it the round buttons. The sheet stops below the card.
struct TopBar: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var bottom: CGFloat = 0

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 8) {
                if app.showsTrip {
                    TripCard().transition(slide)
                } else if tracking.isTracking {
                    TripPill().transition(slide)
                } else {
                    SearchAreaButton().padding(.top, 4)
                }
                if tracking.isTracking { TripQuestions() }
            }
            .opacity(app.menuOpen ? 0.2 : 1) // (glass on glass is not readable)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { bottom = $0 }
            .onChange(of: isCard ? bottom : 0, initial: true) { _, y in app.topCard = y }
            .frame(maxWidth: .infinity)
            // (the fan is wider than its buttons: it goes over what is beside it)
            MapControls().fixedSize().frame(width: RoundGlassButton.size, alignment: .topTrailing)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .animation(.snappy(duration: 0.35), value: app.showsTrip)
        .animation(.snappy(duration: 0.35), value: tracking.isTracking)
        .background { if app.menuOpen { closer } }
    }

    private var isCard: Bool { app.showsTrip || tracking.isTracking }
    private var slide: AnyTransition { still ? .opacity : .move(edge: .top).combined(with: .opacity) }

    /// While the fan is open a tap beside it closes it.
    private var closer: some View {
        Color.clear.contentShape(Rectangle())
            .frame(width: 4000, height: 4000)
            .onTapGesture { withAnimation(still ? .easeOut(duration: 0.15) : .bouncy(duration: 0.35, extraBounce: 0.05)) { app.menuOpen = false } }
            .accessibilityHidden(true)
    }
}

/// The trip on glass over the map: where from, where to, when.
struct TripCard: View {
    var body: some View {
        TripEditor()
            .padding(.vertical, 4)
            .glassEffect(.regular, in: .rect(cornerRadius: 28))
    }
}
