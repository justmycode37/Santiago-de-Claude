import SwiftUI

/// Following a journey (docs/journeys.md "Following a trip", src/app/tracking.ts, live-line.ts): what to do now at the top (the walk
/// to the platform, when it leaves, where to get off), the steps with their live times and platforms, and the buttons to take the map
/// back or stop. The map follows you, turned the way you face, while this screen is open and you have not moved the map.
struct TrackingScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(TrackingStore.self) private var tracking

    private var plan: TripPlan? { tracking.journeyID == journeyID ? tracking.plan : nil }

    var body: some View {
        Group {
            if let plan {
                content(plan)
            } else if tracking.isTracking == false, app.journeys.journey(id: journeyID) == nil {
                ContentUnavailableView("Journey not available", systemImage: "tram.fill",
                                       description: Text("It is not among the journeys offered any more. Go back and choose another."))
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 120)
            }
        }
        .navigationTitle(Text("Following"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { tracking.start(journeyID: journeyID) }
        .onDisappear {
            // (another screen on top of this one, a vehicle's card say, does not end it; leaving it does)
            if !app.path.contains(.tracking(journeyID)) { tracking.stop() }
        }
    }

    // MARK: Content

    private func content(_ plan: TripPlan) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                NowCard(plan: plan, tracking: tracking)
                if tracking.gpsOff {
                    Notice(text: "Location is off: the trip is followed by its timetable. Turn it on in Settings to follow where you are.")
                }
                if let next = NextRide.after(plan: plan, tracking: tracking) { next }
                controls(plan)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(plan.steps, id: \.index) { st in
                        StepRow(plan: plan, step: st, tracking: tracking)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private func controls(_ plan: TripPlan) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if !tracking.following {
                    Button { tracking.follow() } label: { Label("Back to where you are", systemImage: "location.fill") }
                        .buttonStyle(.borderedProminent)
                }
                if tracking.status?.replan == true {
                    Button { tracking.replanFromHere() } label: { Label("Replan", systemImage: "arrow.triangle.2.circlepath") }
                        .buttonStyle(.borderedProminent)
                        .tint(Palette.alert)
                }
                if tracking.track?.arrived == true {
                    Button { finish() } label: { Label("Done", systemImage: "checkmark") }
                        .buttonStyle(.borderedProminent)
                } else {
                    Button(role: .destructive) { finish() } label: { Label("Stop", systemImage: "xmark") }
                        .buttonStyle(.bordered)
                }
            }
        }
    }

    private func finish() {
        tracking.stop()
        app.path.removeAll { $0 == .tracking(journeyID) }
    }
}

// MARK: The top

/// What the trip says now, in a line: "120 m to Platform 7 · S1 in 4 min", "S1 Next stop: Bern · get off", "Off the route · 80 m away".
private struct NowCard: View {
    let plan: TripPlan
    let tracking: TrackingStore

    var body: some View {
        let s = tracking.status
        VStack(alignment: .leading, spacing: 8) {
            if let s {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    sentence(s)
                }
                .font(.title3.weight(.semibold))
                .foregroundStyle(s.kind == .off ? Palette.alert : .primary)
                if s.late > 0 {
                    Label("\(s.late) min late", systemImage: "clock.badge.exclamationmark").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.warn)
                }
                if let c = s.platformChange {
                    Label("Platform changed: \(TripStatusBuilder.platformNumber(c.now)) instead of \(TripStatusBuilder.platformNumber(c.planned))", systemImage: "arrow.triangle.swap")
                        .font(.subheadline.weight(.semibold)).foregroundStyle(Palette.warn)
                }
                if let h = s.hurry {
                    Text(h.text).font(.subheadline.weight(.semibold)).foregroundStyle(h.level == .late ? Palette.alert : h.level == .tight ? Palette.warn : .secondary)
                }
                Text(caption(s)).font(.caption).foregroundStyle(.secondary)
            } else {
                Text(waitingText).font(.title3.weight(.semibold))
                Text("Following starts half an hour before the trip.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background(s), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func sentence(_ s: TripStatus) -> some View {
        if !s.lead.isEmpty { Text(s.lead) }
        if let r = s.rideStep, plan.steps.indices.contains(r), let line = plan.steps[r].shown { LineBadge(line) }
        if !s.text.isEmpty { Text(s.text) }
    }

    private func caption(_ s: TripStatus) -> String {
        switch s.kind {
        case .off: "Tap Replan for a new way from where you are."
        case .gps: tracking.track?.arrived == true ? "" : "By your position"
        case .estimated: "From the live timetable"
        }
    }

    private var waitingText: String {
        guard let first = plan.firstTime else { return "Waiting for the trip" }
        return "Starts at \(SwissTime.clock(UInt32(max(0, first))))"
    }

    private func background(_ s: TripStatus?) -> Color {
        guard let s else { return Color(.secondarySystemBackground) }
        if s.kind == .off { return Palette.alert.opacity(0.16) }
        if s.alight { return Palette.warn.opacity(0.18) }
        return Palette.accent.opacity(0.12)
    }
}

/// What comes after: the next ride, when there is one beyond the one in the card.
private struct NextRide: View {
    let step: TripStep
    let tracking: TrackingStore

    static func after(plan: TripPlan, tracking: TrackingStore) -> NextRide? {
        guard let t = tracking.place ?? tracking.track.map({ TripPlace(i: $0.i, kmIn: $0.kmIn) }), plan.steps.indices.contains(t.i) else { return nil }
        // the ride after the one shown in the card: from the ride under way, else the one after the next
        let current = plan.steps[t.i]
        guard let ride = current.isRide ? plan.nextRide(after: t.i) : plan.nextRide(after: t.i).flatMap({ plan.nextRide(after: $0.index) }) else { return nil }
        return NextRide(step: ride, tracking: tracking)
    }

    var body: some View {
        HStack(spacing: 8) {
            Text("Then").font(.subheadline).foregroundStyle(.secondary)
            if let line = step.shown { LineBadge(line) }
            VStack(alignment: .leading, spacing: 0) {
                Text("to \(step.headsign)").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text("\(step.stops.first?.name ?? "") · \(SwissTime.clock(UInt32(max(0, step.departs ?? 0))))")
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer()
            if let c = TripStatusBuilder.platformChange(step) {
                Text("Pl. \(TripStatusBuilder.platformNumber(c.now))").font(.caption.weight(.semibold)).foregroundStyle(Palette.warn)
            }
        }
        .padding(10)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: The steps

private struct StepRow: View {
    let plan: TripPlan
    let step: TripStep
    let tracking: TrackingStore

    private var current: Int? { tracking.place?.i }
    private var isCurrent: Bool { current == step.index && tracking.track?.arrived != true }
    private var isPast: Bool { (current.map { $0 > step.index } ?? false) || tracking.track?.arrived == true }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            marker
            VStack(alignment: .leading, spacing: 4) {
                if step.isRide { ride } else { walk }
            }
            .padding(.bottom, 14)
            Spacer(minLength: 0)
        }
        .opacity(isPast ? 0.5 : 1)
        .accessibilityElement(children: .combine)
    }

    /// The bar beside the steps: the line's colour for a ride, sun for a walk; a ring where you are.
    private var marker: some View {
        let color: Color = step.shown.map { LineColors.color(for: $0).stroke } ?? Palette.walk
        return VStack(spacing: 0) {
            ZStack {
                Circle().fill(isCurrent ? color : Color.clear).frame(width: 14, height: 14)
                Circle().strokeBorder(color, lineWidth: 2).frame(width: 14, height: 14)
            }
            Rectangle().fill(color.opacity(step.isRide ? 1 : 0.7)).frame(width: step.isRide ? 4 : 2).frame(maxHeight: .infinity)
        }
        .frame(width: 16)
    }

    // A walk or a change

    @ViewBuilder private var walk: some View {
        HStack(spacing: 6) {
            Image(systemName: step.kind == .change ? "arrow.left.arrow.right" : "figure.walk")
            Text(walkTitle).font(.subheadline.weight(.semibold))
        }
        if let line = walkDetail { Text(line).font(.caption).foregroundStyle(.secondary) }
        if tracking.rerouted[step.index] != nil {
            Label("From where you are", systemImage: "arrow.turn.up.right").font(.caption).foregroundStyle(.secondary)
        }
    }

    private var walkTitle: String {
        if step.kind == .change {
            return plan.nextRide(after: step.index).map { "Change to \(TripStatusBuilder.boardName($0))" } ?? "Change"
        }
        if step.isFinal { return "Walk to \(plan.destinationName.isEmpty ? "your destination" : plan.destinationName)" }
        return plan.nextRide(after: step.index).map { "Walk to \(TripStatusBuilder.boardName($0))" } ?? "Walk"
    }

    private var walkDetail: String? {
        var parts: [String] = []
        if step.walkS > 0 { parts.append(SwissTime.shortDuration(Int(step.walkS))) }
        if isCurrent, let t = tracking.place { parts.append("\(TripStatusBuilder.distance(max(0, plan.lens[step.index] - t.kmIn) * 1000)) to go") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    // A ride

    @ViewBuilder private var ride: some View {
        HStack(spacing: 8) {
            if let line = step.shown { LineBadge(line) }
            Text("to \(step.headsign)").font(.subheadline.weight(.semibold)).lineLimit(1)
        }
        if step.cancelled { Text("Cancelled").font(.caption.weight(.semibold)).foregroundStyle(Palette.alert) }
        let shown = shownStops
        ForEach(Array(shown.enumerated()), id: \.offset) { _, row in
            HStack(spacing: 8) {
                Text(row.time).font(.caption.monospacedDigit()).frame(width: 44, alignment: .leading)
                    .foregroundStyle(row.late > 0 ? Palette.warn : .secondary)
                Text(row.name).font(.caption.weight(row.emphasis ? .semibold : .regular)).lineLimit(1)
                if row.late > 0 { Text("+\(row.late)").font(.caption2.weight(.bold)).foregroundStyle(Palette.warn) }
                Spacer(minLength: 0)
                if let p = row.platform { Text(p).font(.caption2.weight(.semibold)).foregroundStyle(row.platformChanged ? Palette.warn : .secondary) }
            }
            .opacity(row.passed ? 0.45 : 1)
        }
    }

    private struct Row {
        var name: String
        var time: String
        var late: Int
        var platform: String?
        var platformChanged: Bool
        var emphasis: Bool
        var passed: Bool
    }

    /// The boarding stop, the stops still ahead if you are on the ride (the next one marked), and where it ends.
    private var shownStops: [Row] {
        let kmIn = isCurrent ? (tracking.place?.kmIn ?? 0) : -1
        let stops = step.stops
        let onIt = isCurrent && kmIn > 0.05
        let next = onIt ? stops.firstIndex { $0.km > kmIn + 0.03 } : nil
        var out: [Row] = []
        for (k, s) in stops.enumerated() {
            let first = k == 0, last = k == stops.count - 1
            // (between: the next stop or two while you are on the ride)
            let between = onIt && !first && !last && (next.map { k == $0 || k == $0 + 1 } ?? false)
            guard first || last || between else { continue }
            let t = first ? s.expectedDep : s.expectedArr
            out.append(Row(name: s.name, time: SwissTime.clock(UInt32(max(0, t ?? 0))), late: first ? s.delayDepMin : s.delayArrMin,
                           platform: first ? platformText(s) : nil, platformChanged: first && s.plannedPlatform != nil,
                           emphasis: first || last || k == next, passed: first && onIt))
        }
        return out
    }

    private func platformText(_ s: TripStop) -> String? {
        let p = TripStatusBuilder.platformNumber(s.platform == "–" ? "" : s.platform)
        return p.isEmpty ? nil : (step.mode == .train ? "Pl. \(p)" : p)
    }
}
