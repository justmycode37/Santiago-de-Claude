import SwiftUI

/// The trips in the side menu: the one under way with what comes next, then the saved ones and those searched for lately, and the way to
/// all of them.
struct SideMenuTrips: View {
    let menu: MenuState
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(TrackingStore.self) private var tracking

    var body: some View {
        let saved = search.savedTrips?.list() ?? [], recent = MenuTrips.recent(search.history.recent(20) { if case .trip = $0.item { true } else { false } }, saved: saved.map(\.title))
        if tracking.isTracking || !saved.isEmpty || !recent.isEmpty {
            MenuHeading("Trips")
            if case .trip(let trip) = tracking.strip, let plan = tracking.plan { underWay(trip, to: plan.destinationName) }
            ForEach(saved.prefix(MenuTrips.shown)) { trip in
                row(Text(verbatim: trip.title), detail: trip.subtitle.components(separatedBy: " · ").first ?? "") { search.openTrip(trip) }
            }
            ForEach(recent) { entry in row(Text(verbatim: entry.item.title)) { search.pick(history: entry) } }
            if saved.count > MenuTrips.shown { row(Text("All trips").foregroundStyle(.secondary)) { app.open(.trips) } }
        }
    }

    private func underWay(_ trip: StripContent.Trip, to name: String) -> some View {
        Button { menu.close(); app.showGuide(trip.id) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("To \(name)").fontWeight(.semibold).lineLimit(1)
                    Circle().fill(Palette.live).frame(width: 8, height: 8).accessibilityLabel("Under way")
                }
                Text(verbatim: trip.title).font(.subheadline).foregroundStyle(trip.isAlert ? Palette.alert : .secondary).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
    }

    private func row(_ title: Text, detail: String = "", action: @escaping () -> Void) -> some View {
        Button { menu.close(); action() } label: {
            HStack(spacing: 8) {
                title.lineLimit(1)
                if !detail.isEmpty { Text(verbatim: detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(1).layoutPriority(-1) }
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressFade())
    }
}
