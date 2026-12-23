import SwiftUI

/// The trips in the side menu: the one under way with a dot, then the saved ones, the latest five, and the way to all of them.
struct SideMenuTrips: View {
    let menu: MenuState
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(TrackingStore.self) private var tracking
    private static let shown = 5

    var body: some View {
        let saved = search.savedTrips?.list() ?? []
        if tracking.isTracking || !saved.isEmpty {
            MenuHeading("Trips")
            if let id = tracking.journeyID, let plan = tracking.plan {
                row(Text("To \(plan.destinationName)"), detail: "", isUnderWay: true) { app.showGuide(id) }
            }
            ForEach(saved.prefix(Self.shown)) { trip in
                row(Text(verbatim: trip.title), detail: trip.subtitle.components(separatedBy: " · ").first ?? "") { search.openTrip(trip) }
            }
            if saved.count > Self.shown { row(Text("All trips").foregroundStyle(.secondary), detail: "") { app.open(.trips) } }
        }
    }

    private func row(_ title: Text, detail: String, isUnderWay: Bool = false, action: @escaping () -> Void) -> some View {
        Button { menu.close(); action() } label: {
            HStack(spacing: 8) {
                title.lineLimit(1)
                if isUnderWay { Circle().fill(Palette.live).frame(width: 8, height: 8).accessibilityLabel("Under way") }
                if !detail.isEmpty { Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
    }
}
