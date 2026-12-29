import SwiftUI

/// A vehicle (apps/web/src/app/live-vehicles.ts popup, vehicle-follow.ts): its line and where it goes, what is known of where it is, how late and
/// how full it is, and the stops it still calls at. The camera goes along with it at once; once a finger has moved the map, "Follow" brings it
/// back. Which one it is stays at the top, whatever is scrolled, with the arrow that leaves it.
struct VehicleCardScreen: View {
    let key: String

    @Environment(AppModel.self) private var app
    @Environment(LiveVehiclesStore.self) private var vehicles
    @Environment(OnboardStore.self) private var onboard
    @Environment(TrackingStore.self) private var tracking
    @Environment(\.dynamicTypeSize) private var typeSize
    /// (coming back to the card is no reason to take the map away from the fingers)
    @State private var wasFollowed = false

    private var vehicle: Kante_V1_Vehicle? { vehicles.vehicle(key) }
    private var trip: Kante_V1_Trip? { vehicles.trip.flatMap { $0.key == key ? $0.trip : nil } }

    var body: some View {
        ScrollView {
            // (what is said of it moves on by the clock)
            TimelineView(.periodic(from: .now, by: 1)) { _ in content }
                .padding(.horizontal, 24)
                .padding(.bottom, 24)
        }
        .sceneScroll()
        .cardEdges()
        .cardHead { head.padding(.top, 20) }
        .ownHeader()
        .accessibilityAction(.escape, leave)
        .onAppear {
            vehicles.open(key)
            if !wasFollowed, vehicles.followedKey != key { vehicles.follow(key) }
            wasFollowed = true
        }
        .onDisappear {
            if !app.mapPath.contains(.vehicle(key)) { vehicles.close(key) }
            onboard.leave(vehicle: key)
        }
        .onChange(of: said) { _, now in if let now { AccessibilityNotification.Announcement(now).post() } }
    }

    private func leave() {
        app.leave(vehicle: key, vehicles)
    }

    /// Its line and where it goes, and whether the map goes along with it.
    private var head: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                RoundGlassButton(
                    "chevron.backward",
                    label: vehicles.followedKey == key ? "Stop following" : "Back",
                    action: leave
                )
                Spacer(minLength: 0)
                follow
            }
            .padding(.horizontal, ShellSize.side)
            name.padding(.horizontal, 24)
        }
        .padding(.bottom, 10)
    }

    private var name: some View {
        // (large text needs the whole width)
        let isLarge = typeSize.isAccessibilitySize
        let layout = isLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8)) : AnyLayout(HStackLayout(
            alignment: .firstTextBaseline,
            spacing: 10
        ))
        return layout {
            if let line = vehicle?.line ?? trip?.line { LineBadge(ShownLine(line, to: headsign)).font(.title3) }
            Text(verbatim: headsign).font(.title2.bold()).lineLimit(isLarge ? 4 : 2).minimumScaleFactor(0.8)
                .dynamicTypeSize(...DynamicTypeSize.accessibility2).fixedSize(
                    horizontal: false,
                    vertical: true
                )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private var follow: some View {
        let isFollowed = vehicles.followedKey == key
        return Button(isFollowed ? "Following" : "Follow") {
            Haptics.play(.toggle(!isFollowed))
            if isFollowed { vehicles.stopFollowing() } else { vehicles.follow(key) }
        }
        .buttonStyle(.chip(on: isFollowed))
        .lineLimit(1)
        .layoutPriority(1)
        // (beside where it goes, which needs the room more in the largest sizes)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityShowsLargeContentViewer()
        .accessibilityLabel("Follow")
        .accessibilityAddTraits(isFollowed ? .isSelected : [])
    }

    private var content: some View {
        let said = vehicles.status(of: key, board: board), next = nextCall
        return VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: said.text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .contentTransition(.opacity)
                if vehicle?.extra == true { Text("Extra journey, not in the timetable").foregroundStyle(.secondary) }
                lateness(next)
                if let o = trip.flatMap({ VehicleStatus.occupancy($0, from: next?.seq ?? 0) }) { crowding(o) }
                mine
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
                Text(late > 0 ? "\(late) min late" : "\(-late) min early")
                    .foregroundStyle(late > 0 ? Palette.alert : .primary).fontWeight(.semibold)
            }
        }
    }

    private func crowding(_ o: Kante_V1_Occupancy) -> some View {
        WrapLayout(spacing: 8, lineSpacing: 3) {
            Text("Expected crowding").foregroundStyle(.secondary)
            if let n = Crowding.level(o.first) { CrowdWord(
                name: String(localized: "1st", comment: "1st class"),
                level: n
            ) }
            if let n = Crowding.level(o.second) { CrowdWord(
                name: String(localized: "2nd", comment: "2nd class"),
                level: n
            ) }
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

    // MARK: On board

    /// The journey from on board it to the destination chosen, and what comes of it: where it leads, the journey opens.
    @ViewBuilder private var mine: some View {
        if onboard.available {
            Button("I’m on this") { Task { await onboard.choose(vehicle: key) } }
                .buttonStyle(.chip())
                .disabled(said != nil && onboard.state.isBusy)
                .padding(.top, 6)
            if let said {
                HStack(spacing: 10) {
                    if onboard.state.isBusy { ProgressView() }
                    Text(verbatim: said).font(.subheadline.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                }
                .transition(.opacity)
            }
        }
    }
    private var said: String? { onboard.asked == key ? onboard.state.said : nil }

    // MARK: Stops

    @ViewBuilder private func stops(_ next: Kante_V1_StopCall?) -> some View {
        if let trip {
            let rows = trip.calls(from: next?.seq ?? 0), color = Rail.line(LineColors.color(for: ShownLine(
                trip.line,
                to: trip.headsign
            )).stroke)
            if !rows.isEmpty, !trip.cancelled {
                VStack(alignment: .leading, spacing: 0) {
                    SheetHeading("Next stops")
                    ForEach(Array(rows.enumerated()), id: \.element.seq) { n, c in
                        let isLast = n == rows.count - 1, size: CGFloat = isLast || n == 0 ? 16 : 11
                        // (open: the system's background is half seen through on the glass of the sheet)
                        RailRow(
                            above: n == 0 && vehicle == nil ? nil : color,
                            below: isLast ? nil : color,
                            padding: 6,
                            begins: n == 0,
                            ring: RailRing(
                                size: CGSize(width: size, height: size),
                                edge: .primary,
                                width: isLast || n == 0 ? 3 : 1.5
                            )
                        ) {
                            RailTime(SheetTime(c, arrival: isLast), strong: n == 0 || isLast)
                        } mark: {} content: {
                            WrapLayout(spacing: 8, lineSpacing: 3) {
                                Text(verbatim: c.stopName).fontWeight(n == 0 || isLast ? .semibold : .regular)
                                    .fixedSize(
                                        horizontal: false,
                                        vertical: true
                                    )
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

extension AppModel {
    /// Out of a vehicle's card: the map stays where it is, with the search and the tabs over it again, or what the card was opened from.
    func leave(vehicle key: String, _ vehicles: LiveVehiclesStore) {
        if vehicles.followedKey == key { vehicles.stopFollowing() }
        paths[.map].removeAll { $0 == .vehicle(key) }
    }
}
