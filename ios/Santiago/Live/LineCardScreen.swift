import CoreLocation
import SwiftUI

/// A line found in the search ("Tram 6"): its vehicles alone are on the map, and here the nearest to follow (`showLine` of
/// src/app/vehicle-follow.ts).
struct LineCardScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var live

    var body: some View {
        ScrollView {
            TimelineView(.periodic(from: .now, by: 3)) { _ in
                if let line = live.line { content(line) }
            }
            .padding(.horizontal, 20)
            .padding(.top, 4)
            .padding(.bottom, 24)
        }
        .navigationTitle(Text("Line"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            guard live.followedKey == nil, let all = live.line?.vehicles, !all.isEmpty else { return }
            app.map.fit(all.map(NearVehicles.at), maxZoom: 15.5)
        }
        .onDisappear { if !app.path.contains(.line) { live.show(line: nil) } }
    }

    private func content(_ line: LineSearch.Group) -> some View {
        let (at, isKnown) = here, all = live.lineVehicles, pick = at.flatMap { NearVehicles.nearest(all, to: $0, known: isKnown) }
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    LineBadge(ShownLine(line.line, to: line.headsigns.first ?? ""), icon: true)
                    Text(verbatim: line.title).font(.title2.bold())
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Text(all.isEmpty ? "None on the way nearby right now" : "\(all.count) on the way nearby · tap one on the map, or here")
                    .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let pick {
                Button { app.open(.vehicle(pick.vehicle.tripKey)) } label: {
                    Label(pick.coming ? "Follow the nearest coming your way" : isKnown ? "Follow the nearest" : "Follow the nearest to the map centre", systemImage: "location.viewfinder")
                        .font(.headline).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 50).background(Palette.accent, in: Capsule())
                }
                .buttonStyle(PressFade())
            }
            if let at {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(NearVehicles.sorted(all, from: at).prefix(3), id: \.tripKey) { v in
                        Button { app.open(.vehicle(v.tripKey)) } label: { row(v, from: at) }.buttonStyle(.row)
                        Divider()
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ v: Kante_V1_Vehicle, from p: CLLocationCoordinate2D) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("to \(Text(verbatim: v.headsign))").font(.body.weight(.semibold))
                Text("Next stop: \(Text(verbatim: v.nextStop)) · \(JourneyTimeline.distance(LiveGeo.distM(p, NearVehicles.at(v))))").font(.subheadline).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary).accessibilityHidden(true)
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }

    /// Where the nearest are counted from: the traveller where the map shows them, else its middle.
    private var here: (CLLocationCoordinate2D?, Bool) {
        if app.location.isAuthorized, let me = app.location.location?.coordinate, let r = app.map.region,
           abs(me.latitude - r.center.latitude) <= r.span.latitudeDelta / 2, abs(me.longitude - r.center.longitude) <= r.span.longitudeDelta / 2 { return (me, true) }
        return (app.map.region?.center, false)
    }
}
