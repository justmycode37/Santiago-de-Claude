import SwiftUI

/// "Ski day" of an area: which valley station to go to, when to leave, which lifts are open and the last way home (`SkiDayStore`).
struct SkiDayScreen: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var day: SkiDayStore?

    var body: some View {
        let info = outdoors.ski.areas.first { $0.id == id }, chosen = day?.chosen
        ScrollViewReader { scroll in
            OutdoorCard(
                title: Text("Ski day"),
                subtitle: info.map { Text(verbatim: $0.shortName) },
                main: chosen.map { c in
                    OutdoorMain("Show the journey") { if let j = day?.journey(c) { app.journeys.open(planned: j) } }
                },
                onClose: { app.close(.skiDay(id)) }
            ) {
                if let day { SkiDayContent(day: day, chosen: chosen) }
            }
            // (what a tap on another station changes is at the top)
            .onChange(of: day?.picked) { _, picked in
                if picked != nil { withAnimation(still ? nil : .snappy) { scroll.scrollTo(
                    SkiDayContent.top,
                    anchor: .top
                ) } }
            }
        }
        .onAppear {
            if day == nil { day = outdoors.skiDay(id) }
            day?.open()
        }
    }
}

private struct SkiDayContent: View {
    let day: SkiDayStore
    let chosen: SkiDayStore.Choice?
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.scenePhase) private var scenePhase
    @State private var picksStart = false
    static let top = "ski-day-top"

    var body: some View {
        SkiDayForm(day: day, picksStart: $picksStart)
            .id(Self.top)
            .sheet(isPresented: $picksStart) { PlacePicker(end: .from, offersMap: false) { place in
                day.start(from: place.map { JourneyEnd($0) })
            } }
            .onChange(of: day.phase == .noStart ? app.location.location?.timestamp : nil) { _, fix in
                if fix != nil { day.located() }
            }
            .onChange(of: said) { _, said in if let said { AccessibilityNotification.Announcement(said).post() } }
            .onChange(of: scenePhase) { _, phase in if phase == .active { day.returned() } }
            .onChange(of: chosen?.id) { _, _ in
                day.lookUpHome()
            } // (another is the best once it is known which lifts are closed)
        if let chosen {
            SkiDayTile(choice: chosen, isBest: chosen.id == day.ranked.first?.id, closedAsOf: day.closedAsOf(chosen))
            VStack(alignment: .leading, spacing: 4) {
                SkiDayLiftsRow(lifts: day.liftsNow, check: day.checkLifts)
                SkiDayHomeRow(choice: chosen) { if let j = day.journeyHome(chosen) { app.journeys.open(planned: j) } }
            }
            others
            OutdoorAttribution(text: "© OpenStreetMap contributors")
        } else {
            note.transition(.opacity)
        }
    }

    /// What VoiceOver says once the stations are compared, and when another one is on show.
    private var said: String? {
        if let chosen {
            let isBest = chosen.id == day.ranked.first?.id
            return [
                isBest ? String(localized: "Best station to go to") : String(localized: "Go to"),
                SkiDayStore.name(chosen.valley),
                String(localized: "Leave \(SwissTime.clock(chosen.leave))")
            ].joined(separator: ", ")
        }
        return switch day.phase {
        case .comparing, .ready: nil
        case .noStart: String(localized: "Where do you start?")
        case .tooLate: String(localized: "Too late for that")
        case .failed(let why, _): why
        }
    }

    // MARK: Where there is no answer

    @ViewBuilder private var note: some View {
        switch day.phase {
        case .comparing, .ready:
            HStack(spacing: 10) { ProgressView(); Text("Comparing the valley stations…").foregroundStyle(.secondary) }
                .frame(maxWidth: .infinity).padding(.vertical, 40)
        case .noStart:
            SheetNote("Where do you start?", detail: Text("Enter where you start from."),
                      symbol: "mappin.and.ellipse")
            {
                Button("Choose a start") { picksStart = true }.buttonStyle(.feltBordered)
            }
        case .tooLate(let canPlanNow):
            SheetNote(
                "Too late for that",
                detail: Text("You cannot be there by then. Try a later time."),
                symbol: "clock"
            ) {
                if canPlanNow { Button("Plan from now") { day.planFromNow() }.buttonStyle(.feltBordered) }
            }
        case .failed(let why, let canRetry):
            SheetNote(verbatim: why, symbol: canRetry ? "wifi.exclamationmark" : "figure.skiing.downhill") {
                if canRetry { Button("Try again") { day.returned() }.buttonStyle(.feltBordered) }
            }
        }
    }

    // MARK: The others

    @ViewBuilder private var others: some View {
        let list = day.ranked.filter { $0.id != chosen?.id }
        VStack(alignment: .leading, spacing: 0) {
            if day
                .isMissingSome
            {
                Text("Not every station could be compared.").font(.subheadline).foregroundStyle(.secondary).padding(
                    .bottom,
                    8
                )
            }
            if !list.isEmpty {
                SheetHeading("Other stations").padding(.top, -12)
                ForEach(list) { c in
                    Button { withAnimation(still ? nil : .snappy) { day.pick(c.id) } } label: {
                        OutdoorRow(title: SkiDayStore.name(c.valley), detail: line(c)) {
                            if day.closedAsOf(c) != nil { LiftStateText(isOpen: false) }
                        }
                    }
                    .buttonStyle(.row)
                }
            }
        }
    }

    /// "Leave 07:12 · at the lift 08:51 · 1 change".
    private func line(_ c: SkiDayStore.Choice) -> String {
        [
            String(localized: "Leave \(SwissTime.clock(c.leave))"),
            String(localized: "at the lift \(SwissTime.clock(c.there))"),
            JourneyTimeline.changesText(c.journey?.rides.count ?? 0)
        ].joined(separator: " · ")
    }
}

/// From where, and when to be at the lift.
private struct SkiDayForm: View {
    let day: SkiDayStore
    @Binding var picksStart: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        let layout = size
            .isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
            AnyLayout(HStackLayout(spacing: 12))
        VStack(alignment: .leading, spacing: 6) {
            Button { picksStart = true } label: {
                layout {
                    Text("From").foregroundStyle(.primary)
                    if !size.isAccessibilitySize { Spacer(minLength: 8) }
                    HStack(spacing: 6) {
                        start.foregroundStyle(Palette.accentInk).lineLimit(size.isAccessibilitySize ? 3 : 1)
                        Image(systemName: "chevron.forward").font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary).accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            .buttonStyle(.row)
            .accessibilityElement(children: .combine)
            Group {
                if size.isAccessibilitySize { // (the system would put the time under the day's end)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("At the lift by").accessibilityHidden(true); at([.date]); at([.hourAndMinute])
                    }
                } else {
                    BesideOrAbove { Text("At the lift by").accessibilityHidden(true); at([.date, .hourAndMinute]) }
                }
            }
            .frame(minHeight: 44)
        }
    }

    private func at(_ parts: DatePicker<Text>.Components) -> some View {
        DatePicker(
            "At the lift by",
            selection: Binding(get: { day.at }, set: { day.be(at: $0) }),
            in: SwissTime.calendar.startOfDay(for: AppClock.now)...,
            displayedComponents: parts
        )
        .labelsHidden()
        .environment(\.timeZone, SwissTime.zone)
        .environment(\.locale, JourneyTimeSheet.locale)
    }

    private var start: Text {
        if let from = day.from { Text(verbatim: JourneyEnd.shown(from.title)) } else if app.location.isKnown,
                                                                                        day
                                                                                            .phase !=
                                                                                            .noStart
        {
            Text("Your location")
        } else { Text("Choose a start") }
    }
}

/// A label and its control: at both ends of a line, or the label above where they do not fit beside each other. (One layout, not one of two
/// views: the picker stays open while a longer date is chosen.)
private struct BesideOrAbove: Layout {
    private let gap = 12.0, lineGap = 6.0

    private func fits(_ sizes: [CGSize], _ width: CGFloat) -> Bool {
        sizes[0].width + gap + sizes[1].width <= width
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) },
            width = proposal.width ?? sizes[0].width + gap + sizes[1].width
        if fits(sizes, width) { return CGSize(width: width, height: max(sizes[0].height, sizes[1].height)) }
        let own = ProposedViewSize(width: width, height: nil)
        return CGSize(
            width: width,
            height: subviews[0].sizeThatFits(own).height + lineGap + subviews[1].sizeThatFits(own).height
        )
    }

    func placeSubviews(in b: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if fits(subviews.map { $0.sizeThatFits(.unspecified) }, b.width) {
            subviews[0].place(at: CGPoint(x: b.minX, y: b.midY), anchor: .leading, proposal: .unspecified)
            subviews[1].place(at: CGPoint(x: b.maxX, y: b.midY), anchor: .trailing, proposal: .unspecified)
        } else {
            let own = ProposedViewSize(width: b.width, height: nil)
            subviews[0].place(at: CGPoint(x: b.minX, y: b.minY), anchor: .topLeading, proposal: own)
            subviews[1].place(at: CGPoint(x: b.minX, y: b.maxY), anchor: .bottomLeading, proposal: own)
        }
    }
}

/// The station on show: when to leave, when you are there, and with what.
private struct SkiDayTile: View {
    let choice: SkiDayStore.Choice
    let isBest: Bool
    let closedAsOf: LiftRadar.Time?

    var body: some View {
        let rides = choice.journey?.rides.count ?? 0
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                (isBest ? Text("Best station to go to") : Text("Go to")).font(.subheadline).foregroundStyle(.secondary)
                Text(verbatim: SkiDayStore.name(choice.valley)).font(.title3.bold()).fixedSize(
                    horizontal: false,
                    vertical: true
                )
            }
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(.isHeader)
            OutdoorFacts(facts: [
                .init(id: "leave", label: "Leave", value: SwissTime.clock(choice.leave)),
                .init(id: "there", label: "At the lift", value: SwissTime.clock(choice.there)),
                .init(
                    id: "time",
                    label: rides == 0 ? "On foot" : rides == 1 ? "Direct" : rides == 2 ? "1 change" :
                        "\(rides - 1) changes",
                    value: SwissTime.shortDuration(
                        from: choice.leave.timeIntervalSince1970,
                        to: choice.there.timeIntervalSince1970
                    )
                ),
            ])
            if let journey = choice.journey {
                JourneyChainView(chain: journey.chain())
                if let line = Self
                    .getOff(journey.journey)
                {
                    Text(line: line).font(.subheadline).foregroundStyle(.secondary).fixedSize(
                        horizontal: false,
                        vertical: true
                    )
                }
            }
            if let closedAsOf {
                let at = SwissTime.clock(closedAsOf.at)
                (closedAsOf.isRead ? Text("Closed when read at \(at).") : Text("Closed as of \(at)."))
                    .font(.subheadline.weight(.medium)).foregroundStyle(Palette.warn)
            }
        }
        .journeyTile()
    }

    /// "Oberterzen, Talstation · then 4 min on foot": where the last ride ends.
    private static func getOff(_ j: Journey) -> String? {
        guard let stop = SportTrip.lastStop(j)?.stopName, !stop.isEmpty else { return nil }
        guard let walk = j.parts.last?.walk, walk.durationS >= 60 else { return stop }
        return [stop, String(localized: "then \(SwissTime.shortDuration(Int(walk.durationS))) on foot")]
            .joined(separator: " · ")
    }
}

/// Which lifts are open, as far as that is known.
private struct SkiDayLiftsRow: View {
    let lifts: SkiDayLifts?
    let check: () -> Void
    @State private var isOpen = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        switch lifts {
        case nil: EmptyView()
        case .mayAsk:
            Button { check() } label: { SkiDayRowLabel(
                title: Text("Check which lifts are open"),
                detail: Text("Asks liftradar.eu."),
                isButton: true
            ) }.buttonStyle(.row)
        case .asking: SkiDayRowLabel(title: Text("Which lifts are open"), detail: Text("Looking it up…"))
        case .unknown: SkiDayRowLabel(
                title: Text("Which lifts are open is not known here"),
                detail: Text("Check with the resort before you go.")
            )
        case .notYet(let at): SkiDayRowLabel(
                title: Text("Which lifts will be open is not known yet"),
                detail: Self.credit(at)
            )
        case .known(let open, let closed, let isToday, let at):
            VStack(alignment: .leading, spacing: 4) {
                Button { withAnimation(still ? nil : .snappy) { isOpen.toggle() } } label: {
                    let all = open.count + closed.count
                    HStack(spacing: 12) {
                        SkiDayRowLabel(
                            title: isToday ? Text("\(open.count) of \(all) reported lifts open") :
                                Text("\(open.count) of \(all) reported lifts open today"),
                            detail: Self.credit(at)
                        )
                        Image(systemName: "chevron.down").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                            .rotationEffect(.degrees(isOpen ? 180 : 0)).accessibilityHidden(true)
                    }
                }
                .buttonStyle(.row)
                .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
                if isOpen {
                    names("Open", open)
                    names("Closed", closed)
                }
                if !isToday {
                    Text("What opens on the day you go is not known yet.").font(.footnote).foregroundStyle(.secondary)
                        .padding(
                            .bottom,
                            10
                        )
                }
            }
        }
    }

    private static func credit(_ at: LiftRadar.Time) -> Text {
        Text(line: LiftRadar.credit(at, now: AppClock.now))
    }

    @ViewBuilder private func names(_ title: LocalizedStringKey, _ list: [String]) -> some View {
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.footnote).foregroundStyle(.secondary)
                PartsText(list.joined(separator: " · ")).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.bottom, 6)
            .accessibilityElement(children: .combine)
        }
    }
}

private struct SkiDayHomeRow: View {
    let choice: SkiDayStore.Choice
    let open: () -> Void

    var body: some View {
        if let last = choice.wayHome {
            Button(action: open) {
                SkiDayRowLabel(
                    title: Text("Last way home: leave \(SwissTime.clock(Date(timeIntervalSince1970: last.start)))"),
                    detail: Text(line: Self.line(last)),
                    isButton: true
                )
            }
            .buttonStyle(.row)
        } else {
            SkiDayRowLabel(title: Text("Last way home"), detail: detail)
        }
    }

    private var detail: Text {
        switch choice.home {
        case .unasked, .asking: Text("Looking it up…")
        case .failed: Text("Could not be looked up right now.")
        case .known(_, canWalk: true): Text("You can walk home.")
        case .known: Text("None found that evening.")
        }
    }

    /// "home 18:42 · 1 h 35 min · 1 change".
    private static func line(_ t: JourneyTimeline) -> String {
        [
            String(localized: "home \(SwissTime.clock(Date(timeIntervalSince1970: t.end)))"),
            SwissTime.shortDuration(from: t.start, to: t.end),
            JourneyTimeline.changesText(t.rides.count)
        ].joined(separator: " · ")
    }
}

/// Two lines, and a chevron where it opens something.
private struct SkiDayRowLabel: View {
    let title: Text
    let detail: Text
    var isButton = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                title.foregroundStyle(.primary)
                detail.font(.subheadline).foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if isButton {
                Image(systemName: "chevron.forward").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 54)
        .accessibilityElement(children: .combine)
    }
}

/// On an area's card: opens its Ski day.
struct SkiDayRow: View {
    let open: () -> Void

    var body: some View {
        Button(action: open) { SkiDayRowLabel(
            title: Text("Ski day"),
            detail: Text("Where to go up, when to leave, the last way home"),
            isButton: true
        ) }.buttonStyle(.row)
    }
}
