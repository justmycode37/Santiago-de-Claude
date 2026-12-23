import SwiftUI

/// A vehicle (src/app/live-vehicles.ts popup, vehicle-follow.ts): its line and where it goes, what is known of where it is, how late and
/// how full it is, and the stops it still calls at. The camera follows it at once where it was chosen in a list, from a tap on the map
/// with "Follow".
struct VehicleCardScreen: View {
    let key: String

    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var vehicles
    @Environment(OnboardStore.self) private var onboard
    @Environment(TrackingStore.self) private var tracking

    private var vehicle: Kante_V1_Vehicle? { vehicles.vehicle(key) }
    private var trip: Kante_V1_Trip? { vehicles.trip.flatMap { $0.key == key ? $0.trip : nil } }

    var body: some View {
        ScrollView {
            // (what is said of it moves on by the clock)
            TimelineView(.periodic(from: .now, by: 1)) { _ in content }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 24)
        }
        .sceneScroll()
        .navigationTitle(Text("Vehicle"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            vehicles.open(key)
            if vehicles.tappedKey != key, vehicles.followedKey != key { vehicles.follow(key) }
        }
        .onDisappear { if !app.path.contains(.vehicle(key)) { vehicles.close(key) } }
        .sensoryFeedback(.selection, trigger: vehicles.followedKey)
    }

    private var content: some View {
        let said = vehicles.status(of: key, board: board), next = nextCall
        return VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                WrapLayout(spacing: 8, lineSpacing: 4) {
                    if let line = vehicle?.line ?? trip?.line { LineBadge(ShownLine(line, to: headsign), icon: true) }
                    if !headsign.isEmpty { Text("to \(Text(verbatim: headsign))").font(.title2.bold()).fixedSize(horizontal: false, vertical: true) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Text(verbatim: said.text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity)
                if vehicle?.extra == true { QuietLine(text: Text("Extra journey, not in the timetable"), symbol: "plus.circle") }
                lateness(next)
                if let o = trip.flatMap({ VehicleStatus.occupancy($0, from: next?.seq ?? 0) }) { crowding(o) }
            }
            actions
            stops(next)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headsign: String { vehicle?.headsign ?? trip?.headsign ?? "" }

    @ViewBuilder private func lateness(_ next: Kante_V1_StopCall?) -> some View {
        if trip?.cancelled == true {
            QuietLine(text: Text("Cancelled today"), symbol: "xmark.octagon.fill", color: Palette.alert).fontWeight(.semibold)
        } else if let next, LiveText.isLive(trip?.liveInfo ?? vehicle?.liveInfo) {
            let late = next.delayMinutes
            if late == 0 { QuietLine(text: Text("On time"), symbol: "checkmark.circle", color: Palette.live) } else {
                QuietLine(text: Text(late > 0 ? "\(late) min late" : "\(-late) min early"), symbol: "clock.badge.exclamationmark", color: late > 0 ? Palette.alert : nil).fontWeight(.semibold)
            }
        }
    }

    private func crowding(_ o: Kante_V1_Occupancy) -> some View {
        WrapLayout(spacing: 8, lineSpacing: 3) {
            Text("Expected crowding").foregroundStyle(.secondary)
            if let n = Crowding.level(o.first) { CrowdWord(name: "1st", level: n) }
            if let n = Crowding.level(o.second) { CrowdWord(name: "2nd", level: n) }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }

    /// The stop it is heading for (or standing at).
    private var nextCall: Kante_V1_StopCall? {
        guard let trip else { return nil }
        if let v = vehicle { return trip.calls.first { $0.seq == v.nextSeq } }
        let p = trip.position
        return trip.calls.first { $0.seq == (p.hasNextSeq ? p.nextSeq : p.seq) } ?? trip.calls.first
    }

    /// The stop it is looked at from: the board it was tapped on, or where the journey's ride is boarded.
    private var board: UInt32? {
        guard let trip, let i = app.path.lastIndex(of: .vehicle(key)), i > 0 else { return nil }
        switch app.path[i - 1] {
        case .departures(let stop): return trip.calls.first { $0.quay.stationID == stop.kanteID }?.seq
        case .journeyDetail, .tracking:
            let t = tracking.trip ?? app.journeys.timeline
            return t?.rides.first { $0.legs.contains { "\($0.tripID)|\($0.serviceDate)" == key } }?.from.seq
        default: return nil
        }
    }

    // MARK: Actions

    private var actions: some View {
        let isFollowed = vehicles.followedKey == key
        return HStack(spacing: 8) {
            CardAction(isFollowed ? "Following" : "Follow", symbol: isFollowed ? "location.fill.viewfinder" : "location.viewfinder", prominent: !isFollowed) {
                if isFollowed { vehicles.stopFollowing() } else { vehicles.follow(key) }
            }
            .accessibilityLabel(isFollowed ? "Stop following" : "Follow")
            // on it already: the journey from on board it, to the destination chosen
            if onboard.available, !tracking.isTracking {
                CardAction("I’m on this", symbol: "figure.seated.side.right") { Task { await onboard.choose(vehicle: key) } }
            }
        }
    }

    // MARK: Stops

    @ViewBuilder private func stops(_ next: Kante_V1_StopCall?) -> some View {
        if let trip {
            let rows = trip.calls(from: next?.seq ?? 0), color = Rail.line(LineColors.color(for: ShownLine(trip.line, to: trip.headsign)).stroke)
            if !rows.isEmpty, !trip.cancelled {
                VStack(alignment: .leading, spacing: 0) {
                    SheetHeading("Next stops")
                    ForEach(Array(rows.enumerated()), id: \.element.seq) { n, c in
                        let isLast = n == rows.count - 1
                        RailRow(above: n == 0 && vehicle == nil ? nil : color, below: isLast ? nil : color, padding: 6) {
                            RailTime(SheetTime(c, arrival: isLast), strong: n == 0 || isLast)
                        } mark: {
                            Circle().fill(.background).overlay { Circle().strokeBorder(.primary, lineWidth: isLast || n == 0 ? 3 : 1.5) }
                                .frame(width: isLast || n == 0 ? 16 : 11, height: isLast || n == 0 ? 16 : 11)
                        } content: {
                            WrapLayout(spacing: 8, lineSpacing: 3) {
                                Text(verbatim: c.stopName).fontWeight(n == 0 || isLast ? .semibold : .regular).fixedSize(horizontal: false, vertical: true)
                                PlatformSign(platform: QuayInfo(c, line: ShownLine(trip.line, to: trip.headsign)))
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        } else if vehicles.trip?.failure == nil {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 20)
        }
    }
}
