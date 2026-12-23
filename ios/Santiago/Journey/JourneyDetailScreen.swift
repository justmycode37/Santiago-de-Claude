import SwiftUI

/// One journey, step by step (docs/journeys.md, src/app/sheet-content.ts): the walks with their directions, floors and
/// doors, each ride with its line, direction, exact platform or stop edge and the stops between, the changes with the
/// time to spare, and what the engine says about the journey. Start, ticket, share and the station in 3D are here.
struct JourneyDetailScreen: View {
    let journeyID: String

    @Environment(AppModel.self) private var app
    @Environment(JourneyStore.self) private var store
    @Environment(SettingsStore.self) private var settings
    @Environment(Addons.self) private var addons

    @State private var shareSheet: ShareItems?
    @State private var sharing = false
    @State private var shareFailed = false

    private var journey: Journey? { store.journey(id: journeyID) }

    var body: some View {
        Group {
            if let j = journey {
                content(j)
            } else {
                ContentUnavailableView("Journey not available", systemImage: "tram.fill",
                                       description: Text("It is not among the journeys offered any more. Go back and choose another."))
            }
        }
        .navigationTitle(Text("Journey"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            store.select(id: journeyID)
            if let j = journey { JourneyMapLayer.fit(j, app: app) }
        }
        .onDisappear { store.focusedPart = nil }
        // the times are live: ask again every 30 seconds while the journey is on screen
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                if Task.isCancelled { break }
                await store.refresh()
            }
        }
        .sheet(item: $shareSheet) { items in
            ActivityView(items: items.items).presentationDetents([.medium, .large])
        }
        .alert(Text("Couldn't share the journey"), isPresented: $shareFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The engine could not keep the journey for a link. Try again in a moment.")
        }
    }

    // MARK: Content

    private func content(_ j: Journey) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(j)
                ForEach(Array(JourneyNotes.topAlerts(j).enumerated()), id: \.offset) { _, a in
                    Notice(text: a.text, severe: a.severity == .severe)
                }
                actions(j)
                steps(j)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 24)
        }
    }

    private func header(_ j: Journey) -> some View {
        let notes = JourneyNotes.rowNotes(j, extraMin: settings.settings.extraChangeMin)
        let first = j.rides.first, last = j.rides.last
        let startsOnRide: Bool = { if case .ride? = j.parts.first { return true } else { return false } }()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                if j.isWalkOnly {
                    Label("Walk", systemImage: "figure.walk").font(.title3.weight(.semibold))
                } else {
                    StopTimeView(expected: j.dep, aimed: startsOnRide ? first?.from.timetabledDep : nil,
                                 late: startsOnRide ? first?.from.lateMinutes(arrival: false) ?? 0 : 0)
                        .font(.title3)
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    StopTimeView(expected: j.arr, aimed: j.timetabledArrival, late: last?.to.lateMinutes(arrival: true) ?? 0)
                        .font(.title3)
                }
                Spacer()
                Text(SwissTime.duration(j.durationS)).font(.headline.monospacedDigit())
            }
            if !j.isWalkOnly {
                HStack(spacing: 4) {
                    ForEach(Array(j.rides.enumerated()), id: \.offset) { n, r in
                        if n > 0 { Image(systemName: "chevron.right").font(.caption2).foregroundStyle(.tertiary) }
                        LineBadge(r.line)
                    }
                }
            }
            HStack(spacing: 8) {
                Text(j.isWalkOnly ? "On foot" : j.transfers == 0 ? "Direct" : "\(j.transfers) change\(j.transfers == 1 ? "" : "s")")
                if j.api.walkS > 0 && !j.isWalkOnly { Text("\(SwissTime.shortDuration(Int(j.api.walkS))) walking") }
                if settings.settings.lessOutside, let o = j.outside { Label("\(o.minutes) min outside", systemImage: "cloud.sun") }
                if notes.cancelled { Text("Cancelled").fontWeight(.semibold).foregroundStyle(Palette.alert) }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.top, 4)
    }

    // MARK: Actions

    private func actions(_ j: Journey) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    app.open(.tracking(j.id))
                } label: {
                    Label("Start", systemImage: "location.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(j.isWalkOnly)

                if addons.isEnabled(.ar) {
                    Button {
                        app.arContext = ARGuidanceContext(journey: j.api, destinationName: app.to?.name)
                        app.showAR = true
                    } label: {
                        Label("AR", systemImage: "camera.viewfinder")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("AR camera for the whole trip: your stop, your vehicle and the way")
                }

                if let ticket = TicketLink.url(for: j) {
                    Link(destination: ticket) {
                        Label("Ticket", systemImage: "ticket")
                    }
                    .buttonStyle(.bordered)
                    .accessibilityLabel("Get a ticket for this journey on sbb.ch")
                }

                Button {
                    Task { await share(j) }
                } label: {
                    if sharing { ProgressView() } else { Label("Share", systemImage: "square.and.arrow.up") }
                }
                .buttonStyle(.bordered)
                .disabled(sharing)

                ForEach(stations3D(j), id: \.uic) { s in
                    Button {
                        app.open(.station3D(s.uic))
                    } label: {
                        Label("3D station · \(s.name)", systemImage: "cube.transparent")
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .scrollClipDisabled()
    }

    /// The stations of the journey that have a 3D model: where it is boarded, changed at and left.
    private func stations3D(_ j: Journey) -> [(uic: String, name: String)] {
        var seen = Set<String>(), out: [(uic: String, name: String)] = []
        for r in j.rides {
            for c in [r.from, r.to] where StationModels.model(for: c) != nil && !seen.contains(c.uic) {
                seen.insert(c.uic)
                out.append((c.uic, c.stopName))
            }
        }
        return Array(out.prefix(3))
    }

    private func share(_ j: Journey) async {
        sharing = true
        defer { sharing = false }
        do {
            let url = try await store.shareURL(for: j)
            let from = store.plannedFrom?.name ?? "My location", to = store.plannedTo?.name ?? ""
            shareSheet = ShareItems(items: ["\(from) to \(to): \(ShareJourney.description(j))", url])
        } catch {
            shareFailed = true
        }
    }

    // MARK: Steps

    private func steps(_ j: Journey) -> some View {
        let focus = store.focusedPart
        return VStack(alignment: .leading, spacing: 0) {
            TerminalRow(time: j.dep, title: store.plannedFrom?.name ?? "My location", symbol: "circle.fill", color: Palette.accentInk)
            ForEach(Array(j.parts.enumerated()), id: \.offset) { i, part in
                Group {
                    switch part {
                    case .walk(let w):
                        WalkStep(journey: j, index: i, walk: w, destination: store.plannedTo?.name,
                                 stepFree: settings.settings.stepFree || settings.settings.wheelchair,
                                 extraChangeMin: settings.settings.extraChangeMin)
                    case .ride(let r):
                        if i > 0, j.parts[i - 1].ride != nil {
                            ChangeNote(journey: j, index: i, station: r.from.stopName, extraChangeMin: settings.settings.extraChangeMin)
                        }
                        RideStep(ride: r, stepFree: settings.settings.stepFree || settings.settings.wheelchair)
                    }
                }
                .opacity(focus == nil || focus == i ? 1 : 0.5)
                .contentShape(Rectangle())
                .onTapGesture {
                    if store.focusedPart == i {
                        store.focusedPart = nil
                        JourneyMapLayer.fit(j, app: app)
                    } else {
                        store.focusedPart = i
                        JourneyMapLayer.fit(j, app: app, part: i)
                    }
                }
            }
            TerminalRow(time: j.timetabledArrival, expected: j.arr, late: j.rides.last?.to.lateMinutes(arrival: true) ?? 0,
                        title: store.plannedTo?.name ?? j.rides.last?.to.stopName ?? "Destination", symbol: "mappin", color: Palette.pin)
        }
    }
}

// MARK: - Pieces

/// A notice from the engine at the top of a journey: warning in tang, severe in rose.
struct Notice: View {
    let text: String
    var severe = false

    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline)
            .foregroundStyle(severe ? Palette.alert : Palette.warn)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background((severe ? Palette.rose : Palette.tang).opacity(0.14), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

/// The first and last row of the steps: where the journey starts and ends.
private struct TerminalRow: View {
    var time: UInt32
    var expected: UInt32?
    var late = 0
    let title: String
    let symbol: String
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            StopTimeView(expected: expected ?? time, aimed: expected != nil ? time : nil, late: late, stacked: true)
                .frame(width: 64, alignment: .leading)
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(color).frame(width: 14)
            Text(title).font(.headline)
            Spacer(minLength: 0)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// The rail down the left of a step: solid in the line's colour for a ride, dashed in sun for a walk.
private struct Rail: View {
    let color: Color
    var dashed = false

    var body: some View {
        RailLine()
            .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: dashed ? .butt : .round, dash: dashed ? [5, 5] : []))
            .frame(width: 5)
            .padding(.leading, 64 + 10 + 4.5)
    }
}

private struct RailLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.midX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        return p
    }
}

/// One ride: where it is boarded, its line and direction, the stops between, and where it is left.
private struct RideStep: View {
    let ride: JourneyRide
    let stepFree: Bool

    @State private var showStops = false
    @State private var showWays = false

    private var color: LineColor { LineColors.color(for: ride.line) }
    private var ways: [JourneyNotes.Way] { JourneyNotes.otherWays(ride) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            stop(ride.from, departure: true)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Color.clear.frame(width: 64 + 14 + 10, height: 1)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        LineBadge(ride.line)
                        Text("→ \(ride.headsign)").font(.subheadline.weight(.medium)).lineLimit(2)
                    }
                    notes
                    DisclosureGroup(isExpanded: $showStops) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(ride.intermediate.enumerated()), id: \.offset) { _, c in
                                HStack(spacing: 10) {
                                    Text(SwissTime.clock(optional: c.expectedDep ?? c.expectedArr ?? c.timetabledDep))
                                        .font(.caption.monospacedDigit()).foregroundStyle(c.lateMinutes(arrival: false) > 0 ? Palette.alert : .secondary)
                                        .frame(width: 44, alignment: .leading)
                                    Text(c.stopName).font(.subheadline)
                                    if c.onRequest { Text("On request").font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                        }
                        .padding(.top, 4)
                    } label: {
                        let n = ride.stops.count - 1
                        Text("\(n) stop\(n == 1 ? "" : "s") · \(SwissTime.shortDuration(rideSeconds))")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .disabled(ride.intermediate.isEmpty)
                    leeway
                }
            }
            stop(ride.to, departure: false)
        }
        .padding(.vertical, 8)
        .background(alignment: .leading) { Rail(color: color.stroke) }
    }

    private var rideSeconds: Int {
        guard let a = ride.from.expectedDep ?? ride.from.timetabledDep, let b = ride.to.expectedArr ?? ride.to.timetabledArr else { return 0 }
        return Int(b) - Int(a)
    }

    /// Cancelled, runs every so often, goes on as another line.
    @ViewBuilder private var notes: some View {
        if ride.cancelled {
            Label("Cancelled", systemImage: "xmark.octagon.fill").font(.subheadline.weight(.semibold)).foregroundStyle(Palette.alert)
        }
        ForEach(JourneyNotes.continuesText(ride), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
        if !JourneyNotes.headwayText(ride).isEmpty {
            Text(JourneyNotes.headwayText(ride)).font(.caption).foregroundStyle(.secondary)
        }
    }

    /// Under a ride, quietly: what else would do, and where else the change works.
    @ViewBuilder private var leeway: some View {
        if !ways.isEmpty {
            DisclosureGroup(isExpanded: $showWays) {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(Array(ways.enumerated()), id: \.offset) { _, w in
                        HStack(spacing: 8) {
                            switch w.kind {
                            case .ride:
                                if let l = w.line { LineBadge(l, compact: true) }
                                Text(SwissTime.clock(w.dep)).font(.caption.weight(.semibold).monospacedDigit())
                                Text("\(w.board ?? "") → \(w.alight ?? "")").font(.caption).lineLimit(1)
                            case .stay:
                                if let l = w.line { LineBadge(l, compact: true) }
                                Text("Stay on to \(w.alight ?? "")").font(.caption)
                            case .walk:
                                Image(systemName: "figure.walk").font(.caption)
                                Text("Walk \(SwissTime.shortDuration(w.walkS))").font(.caption)
                            }
                            Spacer(minLength: 0)
                            if w.kind != .walk, w.walkS >= 60 { Text("\(SwissTime.shortDuration(w.walkS)) on foot").font(.caption2).foregroundStyle(.secondary) }
                        }
                    }
                }
                .padding(.top, 4)
            } label: {
                HStack(spacing: 4) {
                    Text("Or")
                    ForEach(Array(uniqueWayLines.prefix(4).enumerated()), id: \.offset) { _, l in LineBadge(l, compact: true) }
                    if ways.contains(where: { $0.kind == .walk }) { Text(uniqueWayLines.isEmpty ? "walk" : "· walk") }
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        let others = JourneyNotes.otherChangeStops(ride)
        if !others.isEmpty {
            Text("The change also works at \(others.map { $0.alight.quay.stationName }.joined(separator: ", "))")
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private var uniqueWayLines: [ShownLine] {
        var seen = Set<String>(), out: [ShownLine] = []
        for w in ways {
            guard let l = w.line, w.kind != .walk, seen.insert("\(l.category)|\(l.name)").inserted else { continue }
            out.append(l)
        }
        return out
    }

    /// A boarding or leaving stop: the time, the station, the exact platform or stop edge.
    private func stop(_ c: Kante_V1_StopCall, departure: Bool) -> some View {
        let late = c.lateMinutes(arrival: !departure)
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            StopTimeView(expected: departure ? c.expectedDep : c.expectedArr, aimed: departure ? c.timetabledDep : c.timetabledArr, late: late, stacked: true)
                .frame(width: 64, alignment: .leading)
            Image(systemName: "circle.fill").font(.system(size: 10)).foregroundStyle(color.stroke).frame(width: 14)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.stopName).font(.headline)
                if let title = QuayText.title(c, line: ride.line) {
                    HStack(spacing: 6) {
                        Text(title).font(.subheadline.weight(.medium))
                        if let was = QuayText.changedFrom(c) {
                            Text("was \(was)").font(.caption.weight(.semibold)).foregroundStyle(Palette.alert)
                        }
                    }
                } else if c.quay.noun != .unspecified || c.quay.precision == .station {
                    Text("Stop").font(.subheadline).foregroundStyle(.secondary)
                }
                if let detail = QuayText.detail(c) { Text(detail).font(.caption).foregroundStyle(.secondary) }
                if stepFree, let a = JourneyNotes.access(c.quay.access) {
                    Label(a.text, systemImage: a.ok ? "figure.roll" : "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(a.ok ? Color.secondary : Palette.warn)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Between two rides that need no walk: the change, and the time to spare.
private struct ChangeNote: View {
    let journey: Journey
    let index: Int
    let station: String
    let extraChangeMin: Int

    var body: some View {
        if let s = JourneyNotes.spare(atPart: index, in: journey) {
            HStack(spacing: 10) {
                Color.clear.frame(width: 64 + 14 + 10, height: 1)
                Label("Change at \(station) · \(JourneyNotes.spareText(s))", systemImage: "arrow.triangle.swap")
                    .font(.subheadline)
                    .foregroundStyle(s < 0 ? Palette.alert : (s < 120 || (extraChangeMin > 0 && s < extraChangeMin * 60)) ? Palette.warn : .secondary)
            }
            .padding(.vertical, 6)
        }
    }
}

/// One walk: to the first stop, a change between rides, or to the destination, with its facts and directions.
private struct WalkStep: View {
    let journey: Journey
    let index: Int
    let walk: Kante_V1_Walk
    let destination: String?
    let stepFree: Bool
    let extraChangeMin: Int

    @State private var showDirections = false

    private var nextRide: JourneyRide? { journey.parts[(index + 1)...].compactMap(\.ride).first }
    private var spare: Int? { walk.kind == .transfer ? JourneyNotes.spare(atPart: index, in: journey) : nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Color.clear.frame(width: 64 + 14 + 10, height: 1)
                VStack(alignment: .leading, spacing: 4) {
                    Label(title, systemImage: "figure.walk").font(.subheadline.weight(.semibold))
                    Text(facts).font(.caption).foregroundStyle(.secondary)
                    if let s = spare {
                        let tight = s < 120 || (extraChangeMin > 0 && s < extraChangeMin * 60)
                        Text(JourneyNotes.spareText(s).prefix(1).uppercased() + JourneyNotes.spareText(s).dropFirst())
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(s < 0 ? Palette.alert : tight ? Palette.warn : .secondary)
                    }
                    ForEach(extraNotes, id: \.self) { Text($0).font(.caption).foregroundStyle(Palette.warn) }
                    ForEach(Array(JourneyNotes.walkAlerts(journey, walk).enumerated()), id: \.offset) { _, a in
                        Text(a.text).font(.caption).foregroundStyle(Palette.warn)
                    }
                    if !walk.steps.isEmpty {
                        DisclosureGroup("Directions", isExpanded: $showDirections) {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(Array(walk.steps.enumerated()), id: \.offset) { _, s in
                                    DirectionRow(step: s)
                                }
                                if walk.hasDoor, walk.door.hasAddr {
                                    Label("Door: \(walk.door.addr)", systemImage: "door.left.hand.open").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.top, 4)
                        }
                        .font(.subheadline)
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .background(alignment: .leading) { Rail(color: Palette.walk, dashed: true) }
    }

    private var title: String {
        let mins = SwissTime.shortDuration(Journey.shownSeconds(walk))
        switch walk.kind {
        case .transfer:
            var to = walk.to.name
            if let next = nextRide {
                to = QuayText.title(next.from, line: next.line).map { "\(next.from.stopName), \($0.lowercased())" } ?? next.from.stopName
            }
            return "Change · walk \(mins) to \(to)"
        case .access:
            let to = nextRide?.from.stopName ?? walk.to.name
            return "Walk \(mins)\(to.isEmpty ? "" : " to \(to)")"
        default:
            let to = destination ?? walk.to.name
            return "Walk \(mins)\(to.isEmpty ? "" : " to \(to)")"
        }
    }

    private var facts: String {
        var parts: [String] = []
        if walk.distanceM > 0 { parts.append(walk.distanceM >= 1000 ? String(format: "%.1f km", Double(walk.distanceM) / 1000) : "\(walk.distanceM) m") }
        parts.append(contentsOf: JourneyNotes.walkFeatures(walk))
        if JourneyNotes.isStepFree(walk, stepFreeAsked: stepFree) { parts.append("Step-free") }
        return parts.joined(separator: " · ")
    }

    /// What the walk adds: to leave in time, a change shorter than the official time, a way not checked.
    private var extraNotes: [String] {
        var out: [String] = []
        if walk.kind == .access, let ride = nextRide {
            let early = JourneyNotes.earlyText(walkArrival: walk.arr, rideDeparture: ride.from.expectedDep)
            if !early.isEmpty { out.append("Leave by \(SwissTime.clock(walk.dep)) \(early)") }
        }
        if walk.kind == .transfer, walk.hasOfficialMinS, let s = spare {
            let wait = s + Int(walk.durationS)
            let text = JourneyNotes.officialShort(waitS: wait, officialMinS: walk.officialMinS)
            if !text.isEmpty { out.append(text) }
        }
        if JourneyNotes.stepFreeUnknown(walk, stepFreeAsked: stepFree) { out.append(JourneyNotes.stepFreeUnknownText) }
        else if walk.approximate { out.append("No walking route found: the time is a guess from the distance") }
        if walk.noStepFreeDoor { out.append("No step-free entrance at the destination") }
        return out
    }
}

/// One written direction of a walk: stairs, a lift, a door, the platform …
private struct DirectionRow: View {
    let step: Kante_V1_WalkStep

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: Self.symbol(step.kind)).font(.caption).foregroundStyle(Palette.accentInk).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(step.text).font(.subheadline)
                if let floors = floorText { Text(floors).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            if step.distM >= 10 { Text("\(step.distM) m").font(.caption).foregroundStyle(.secondary) }
        }
    }

    private var floorText: String? {
        guard step.hasLevel, step.hasToLevel, step.level != step.toLevel else { return nil }
        return "Floor \(QuayText.level(step.level)) → \(QuayText.level(step.toLevel))"
    }

    static func symbol(_ k: Kante_V1_WalkStepKind) -> String {
        switch k {
        case .depart: return "figure.walk.departure"
        case .walk: return "figure.walk"
        case .cross: return "arrow.left.arrow.right"
        case .stairsUp, .stairsDown: return "figure.stairs"
        case .escalatorUp: return "chevron.up.2"
        case .escalatorDown: return "chevron.down.2"
        case .lift: return "arrow.up.arrow.down"
        case .rampUp: return "arrow.up.right"
        case .rampDown: return "arrow.down.right"
        case .enter: return "door.left.hand.open"
        case .exit: return "door.left.hand.closed"
        case .platform: return "tram.fill"
        case .arrive: return "mappin.circle.fill"
        default: return "figure.walk"
        }
    }
}

/// What the share sheet is given.
struct ShareItems: Identifiable {
    let id = UUID()
    let items: [Any]
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
