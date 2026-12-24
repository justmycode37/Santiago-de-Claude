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
                .padding(.horizontal, 24)
                .padding(.top, app.mapPath.first == .vehicle(key) ? 26 : 0) // (the first in the sheet has no bar above it, and the sheet's edge is there)
                .padding(.bottom, 24)
        }
        .sceneScroll()
        .softEdges()
        .safeAreaBar(edge: .bottom, spacing: 0) { actions }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            vehicles.open(key)
            if vehicles.tappedKey != key, vehicles.followedKey != key { vehicles.follow(key) }
        }
        .onDisappear {
            if !app.mapPath.contains(.vehicle(key)) { vehicles.close(key) }
            onboard.leave(vehicle: key)
        }
        .onChange(of: said) { _, now in if let now { AccessibilityNotification.Announcement(now).post() } }
    }

    private var content: some View {
        let said = vehicles.status(of: key, board: board), next = nextCall
        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 8) {
                    if let line = vehicle?.line ?? trip?.line { LineBadge(ShownLine(line, to: headsign)).font(.title3) }
                    if !headsign.isEmpty { Text(verbatim: headsign).font(.largeTitle.bold()).dynamicTypeSize(...DynamicTypeSize.accessibility2).fixedSize(horizontal: false, vertical: true) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
                Text(verbatim: said.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).contentTransition(.opacity)
                if vehicle?.extra == true { Text("Extra journey, not in the timetable").foregroundStyle(.secondary) }
                lateness(next)
                if let o = trip.flatMap({ VehicleStatus.occupancy($0, from: next?.seq ?? 0) }) { crowding(o) }
            }
            stops(next)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headsign: String { vehicle?.headsign ?? trip?.headsign ?? "" }

    @ViewBuilder private func lateness(_ next: Kante_V1_StopCall?) -> some View {
        if trip?.cancelled == true {
            Text("Cancelled today").foregroundStyle(Palette.alert).fontWeight(.semibold)
        } else if let next, LiveText.isLive(trip?.liveInfo ?? vehicle?.liveInfo) {
            let late = next.delayMinutes
            if late == 0 { Text("On time").fontWeight(.semibold) } else {
                Text(late > 0 ? "\(late) min late" : "\(-late) min early").foregroundStyle(late > 0 ? Palette.alert : .primary).fontWeight(.semibold)
            }
        }
    }

    private func crowding(_ o: Kante_V1_Occupancy) -> some View {
        WrapLayout(spacing: 8, lineSpacing: 3) {
            Text("Expected crowding").foregroundStyle(.secondary)
            if let n = Crowding.level(o.first) { CrowdWord(name: String(localized: "1st", comment: "1st class"), level: n) }
            if let n = Crowding.level(o.second) { CrowdWord(name: String(localized: "2nd", comment: "2nd class"), level: n) }
        }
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
        guard let trip, let i = app.mapPath.lastIndex(of: .vehicle(key)), i > 0 else { return nil }
        switch app.mapPath[i - 1] {
        case .departures(let stop): return trip.calls.first { $0.quay.stationID == stop.kanteID }?.seq
        case .journeyDetail, .tracking:
            let t = tracking.trip ?? app.journeys.timeline
            return t?.rides.first { $0.legs.contains { "\($0.tripID)|\($0.serviceDate)" == key } }?.from.seq
        default: return nil
        }
    }

    // MARK: Actions

    /// They float at the foot of the sheet: following it, and the journey from on board it to the destination chosen.
    private var actions: some View {
        let isFollowed = vehicles.followedKey == key, isMine = onboard.available && !tracking.isTracking
        return VStack(spacing: 6) {
            if let said {
                HStack(spacing: 10) {
                    if onboard.state.isBusy { ProgressView() }
                    Text(verbatim: said).font(.subheadline.weight(.medium)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 22))
                .padding(.horizontal, 20)
                .transition(.opacity)
            }
            FootBar(title: isFollowed ? nil : "Follow") { Haptics.play(.toggle(true)); vehicles.follow(key) } others: {
                if isFollowed { word(Text("Stop following")) { Haptics.play(.toggle(false)); vehicles.stopFollowing() } }
                if isMine { word(Text("I’m on this")) { Task { await onboard.choose(vehicle: key) } }.disabled(said != nil && onboard.state.isBusy) }
                if isFollowed { Spacer(minLength: 0) }
            }
        }
        .animation(.snappy(duration: 0.25), value: said)
    }
    /// What comes of "I’m on this": where it leads, the journey opens.
    private var said: String? { onboard.asked == key ? onboard.state.said : nil }

    private func word(_ title: Text, action: @escaping () -> Void) -> some View {
        Button(action: action) { title.fontWeight(.medium).lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 6) }.floating()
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
