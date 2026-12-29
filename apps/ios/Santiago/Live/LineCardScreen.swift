import CoreLocation
import SwiftUI

/// A line found in the search ("Tram 6"): its vehicles alone are on the map, and here the nearest to follow (`showLine` of
/// apps/web/src/app/vehicle-follow.ts).
struct LineCardScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var live

    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 3)) { _ in
                if let line = live.line { content(line) }
            }
            .padding(.horizontal, 24)
            .padding(.top, app.mapPath.first == .line ? 26 : 0) // (as a vehicle's)
            .padding(.bottom, 24)
        }
        .softEdges()
        .footBar {
            TimelineView(.periodic(from: .now, by: 3)) { _ in nearest }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard live.followedKey == nil, let all = live.line?.vehicles, !all.isEmpty else { return }
            app.map.fit(all.map(NearVehicles.at), maxZoom: 15.5)
        }
        .onDisappear { if !app.mapPath.contains(.line) { live.show(line: nil) } }
    }

    private func content(_ line: LineSearch.Group) -> some View {
        let (at, _) = here, all = live.lineVehicles
        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: line.title).font(.largeTitle.bold()).dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .accessibilityAddTraits(.isHeader)
                PartsText(all.isEmpty ? String(localized: "None on the way nearby right now") :
                    all.count == 1 ? String(localized: "1 on the way nearby · tap it on the map, or here") :
                    String(localized: "\(all.count) on the way nearby · tap one on the map, or here"))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let at {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(NearVehicles.sorted(all, from: at).prefix(3), id: \.tripKey) { v in
                        Button { app.open(.vehicle(v.tripKey)) } label: { row(v, line, from: at) }.buttonStyle(.row)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var nearest: some View {
        let (at, isKnown) = here
        if let pick = at.flatMap({ NearVehicles.nearest(live.lineVehicles, to: $0, known: isKnown) }) {
            FootBar(title: pick
                .coming ? "Follow the nearest coming your way" : isKnown ? "Follow the nearest" :
                "Follow the nearest to the map centre") { app.open(.vehicle(pick.vehicle.tripKey)) } others: {}
        }
    }

    private func row(_ v: Kante_V1_Vehicle, _ line: LineSearch.Group, from p: CLLocationCoordinate2D) -> some View {
        HStack(spacing: 14) {
            LineBadge(ShownLine(line.line, to: v.headsign))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: v.headsign).font(.body.weight(.semibold))
                Text(
                    "Next stop: \(Text(verbatim: v.nextStop)) · \(JourneyTimeline.distance(LiveGeo.distM(p, NearVehicles.at(v))))"
                )
                .font(.subheadline).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    /// Where the nearest are counted from: the traveller where the map shows them, else its middle.
    private var here: (CLLocationCoordinate2D?, Bool) {
        if app.location.isAuthorized, let me = app.location.location?.coordinate, let r = app.map.region,
           abs(me.latitude - r.center.latitude) <= r.span.latitudeDelta / 2,
           abs(me.longitude - r.center.longitude) <= r.span.longitudeDelta / 2
        { return (
            me,
            true
        ) }
        return (app.map.region?.center, false)
    }
}
