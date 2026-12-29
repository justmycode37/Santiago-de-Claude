import SwiftUI

/// What stands over the map at the top of the screen: the trip's card while journeys or a journey are open, over the guide the bar of the
/// trip, what the app asks on the way, and at the end the map's round buttons: beside the bar, and under the card, which has the whole
/// width as on the timetable's page. The sheet stops below the card, and below the bar.
struct MapTopBar: View {
    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.accessibilityReduceMotion) private var still
    /// The lower edges of the trip's card and of the bar under way, each while it is up (one goes while the other comes), and of the
    /// question under it; 0 without one.
    @State private var card: CGFloat = 0
    @State private var pill: CGFloat = 0
    @State private var question: CGFloat = 0

    /// The guide is open; else the strip has the trip (App/Shell/Strip.swift).
    private var isGuiding: Bool { if case .tracking? = app.mapPath.last { return tracking.isTracking }; return false }

    var body: some View {
        VStack(spacing: MapButtons.gap) {
            if app.showsTrip {
                TripCard()
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { card = $0 }
                    .transition(slide)
            }
            HStack(alignment: .top, spacing: 10) {
                VStack(spacing: 8) {
                    if isGuiding {
                        TripPill()
                            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { pill = $0 }
                            .transition(slide)
                    } else if !app.showsTrip {
                        SearchAreaButton().padding(.top, 4)
                    }
                    TripQuestions()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height > 0 ? $0.frame(in: .global).maxY : 0
                        } action: { question = $0 }
                }
                .frame(maxWidth: .infinity)
                MapControls()
            }
        }
        .padding(.horizontal, app.showsTrip ? 4 : 0) // (with the card's edges where the timetable's page has them)
        .animation(.smooth(duration: 0.35), value: app.mapPath.last)
        .animation(.smooth(duration: 0.35), value: tracking.isTracking)
        .onChange(of: edge, initial: true) { _, y in app.topCard = y }
    }

    private var edge: CGFloat {
        tracking.isAsking && question > 0 ? question : app.showsTrip ? card : isGuiding ? pill : 0
    }
    private var slide: AnyTransition { still ? .opacity : .move(edge: .top).combined(with: .opacity) }
}

/// The trip on glass over the map, as it is on the timetable's page: where from, where to, when (`TripEditor`).
struct TripCard: View {
    var body: some View {
        TripEditor()
            .padding(.top, 6)
            .padding(.bottom, 12)
            .glassEffect(.regular, in: .rect(cornerRadius: 26))
            .dynamicTypeSize(...DynamicTypeSize
                .accessibility2) // (larger it would leave nothing of the map; the search it opens has every size)
    }
}
