import SwiftUI

/// The vehicle of a ride that the map goes along with (`.follow-card`, src/app/vehicle-follow.ts): over the map in place of the trip's card, while the
/// sheet is low. A finger that moves the map ends it, as does "End".
struct FollowCard: View {
    let ride: LiveVehiclesStore.FollowedRide
    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var vehicles
    @Environment(TrackingStore.self) private var tracking

    /// The journey is still there.
    private var hasJourney: Bool { app.showsTrip || tracking.isTracking }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .circular)
        HStack(spacing: 10) {
            HStack(spacing: 10) {
                LineBadge(ride.line, size: .large)
                VStack(alignment: .leading, spacing: 2) {
                    Text("to \(Text(verbatim: ride.headsign))").type(15, 600, line: 19)
                    // (what is said of it moves on by the clock)
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        Text(verbatim: vehicles.status(of: ride.key, board: ride.board).text).type(13, line: 17).foregroundStyle(Palette.ink2)
                    }
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .accessibilityElement(children: .combine)
            Button { vehicles.stopFollowing() } label: { Text("End").frame(minWidth: 40, minHeight: 44) }
                .buttonStyle(.pill(.small))
                .accessibilityLabel("Stop following \(ride.line.label)")
        }
        .padding(8)
        .padding(.leading, 2)
        .foregroundStyle(Palette.ink)
        .overlay { shape.inset(by: -0.25).stroke(Palette.hair, lineWidth: 0.5) }
        .surface(Palette.surface, in: shape)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Following a vehicle")
        .onAppear { AccessibilityNotification.ScreenChanged().post() }
        .onChange(of: hasJourney) { _, has in if !has { vehicles.stopFollowing() } }
    }
}
