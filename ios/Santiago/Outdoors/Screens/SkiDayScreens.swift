import SwiftUI

/// "Ski day" (src/extensions/ski/day-sheet.ts): the ski areas, the nearest first. One that is tapped is the day there (`SkiDayScreen`).
struct SkiAreasScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @FocusState private var isTyping: Bool

    var body: some View {
        @Bindable var days = outdoors.skiDays
        let areas = days.areas(mapCentre: SportPoint(app.map.center))
        ScrollView {
            VStack(spacing: 0) {
                CardField("Search ski areas", text: $days.query, isTyping: $isTyping).padding(.top, 4).padding(.horizontal, 16).padding(.bottom, 10)
                if areas.isEmpty { CardEmpty(text: Text("No ski area by that name.")) }
                ForEach(areas, id: \.area.id) { a in
                    CardRow(Text(verbatim: a.area.name), line: Text("\(String(Int(a.km.rounded()))) km away"), isFirst: a.area.id == areas.first?.area.id) {
                        isTyping = false
                        app.open(.outdoor(.skiDay(a.area.id)))
                    } sign: {
                        IconDisc(icon: Sport.ski.icon, glyph: 20, line: 2, ground: Palette.navy)
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .sheetHead {
            SheetHeader(Text("Ski day"), subtitle: Text("Where to go up, when to leave, the last way home"), onClose: { app.close(.skiDay(nil)) })
        }
        .accessibilityAction(.escape) { app.close(.skiDay(nil)) }
        .onChange(of: isTyping) { _, typing in if typing { app.detent = .full } }
    }
}

/// A day in one ski area: from where, which day, by when; then which valley station to go to, when to leave, which lifts are open, and the last
/// way home.
struct SkiDayScreen: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @State private var start: SearchSession?
    @State private var typed = ""
    @FocusState private var isTyping: Bool
    @Environment(SearchStore.self) private var search
    @Environment(\.scenePhase) private var scenePhase

    private var area: SportAreaInfo? { outdoors.ski.areas.first { $0.id == id } }
    private var day: SkiDayStore? { outdoors.skiDays.day.flatMap { $0.areaID == id ? $0 : nil } }
    private var isEmpty: Bool { typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Places are suggested for where from: only they show then.
    private var suggests: Bool { isTyping && start?.isDone == true && !isEmpty && typed != shownStart }
    /// The start in the field; "": where you are.
    private var shownStart: String { day?.from.map { JourneyEnd.shown($0.title) } ?? "" }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    from.id("top")
                    if suggests { hits } else if let day {
                        HStack(spacing: 8) {
                            SkiDayTime(label: "Day", day: day.at) { day.be(at: $0) }
                            SkiDayTime(label: "At the lift by", time: day.at) { day.be(at: $0) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        SkiDayAnswer(day: day) { withAnimation { scroll.scrollTo("top") } }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .sheetHead {
            SheetHeader(Text(verbatim: area?.name ?? ""), back: SheetBack("All ski areas") { app.close(.skiDay(id)) }, onClose: { app.close(.skiDay(nil)) })
        }
        .accessibilityAction(.escape) { app.close(.skiDay(id)) }
        .onAppear(perform: show)
        .onChange(of: isTyping) { _, typing in if typing { app.detent = .full } else { typed = shownStart } }
        .onChange(of: typed, type)
        .onChange(of: shownStart) { _, title in typed = title }
        // (a position to start from, where there was none; not while a start is typed)
        .onChange(of: day?.phase == .noStart && isEmpty ? app.location.location?.timestamp : nil) { _, fix in if fix != nil { day?.located() } }
        .onChange(of: scenePhase) { _, phase in if phase == .active { day?.returned() } }
    }

    /// Also when it is back from a journey: the map shows the area again.
    private func show() {
        outdoors.skiDays.day(id)?.open()
        typed = shownStart
        // (the web's: 16 points under what is at the top, and over the sheet)
        if let box = area?.box { app.map.fit(box.geoBox, maxZoom: 15, room: .init(top: -24, sides: 20, bottom: -48)) }
    }

    // MARK: Where from

    private var from: some View {
        CardField(app.location.isKnown && day?.phase != .noStart ? "Your location" : "Where from?", label: "From", text: $typed, isTyping: $isTyping, leading: 44, promptColor: Palette.ink)
            .overlay(alignment: .leading) { Icon(.pin(.from), width: 18, height: 22).padding(.leading, 14).allowsHitTesting(false) }
            .onSubmit { if let first = start?.results.first, suggests { pick(first) } }
            .padding(.top, 4)
            .padding(.horizontal, 16)
    }

    private func type(_ old: String, _ new: String) {
        guard isTyping else { return }
        if isEmpty {
            start?.stop()
            if day?.from != nil { day?.start(from: nil) } else { day?.located() }
            return
        }
        if start == nil { start = search.makeSession(.from) }
        start?.type(new.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func pick(_ r: SearchResult) {
        start?.stop()
        isTyping = false
        day?.start(from: JourneyEnd(r.appPlace))
        app.detent = .mid
    }

    @ViewBuilder private var hits: some View {
        let found = Array((start?.results ?? []).prefix(5))
        VStack(spacing: 0) {
            if found.isEmpty { CardEmpty(text: start?.message == .noResults ? Text("No place by that name.") : Text("The search does not answer right now.")) }
            ForEach(found) { r in
                CardRow(Text(verbatim: r.title), line: r.subtitle.isEmpty ? nil : Text(verbatim: SearchWords.string(r.subtitle)), isFirst: r.id == found.first?.id) { pick(r) }
            }
        }
        .padding(.top, 8)
    }
}

/// Which station to go to, or why there is none.
private struct SkiDayAnswer: View {
    let day: SkiDayStore
    let toTop: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let c = day.chosen { SkiDayPlan(day: day, choice: c, toTop: toTop) } else if let why { SkiDaySaid(text: Text(verbatim: why)) }
            if day.phase == .tooLate(canPlanNow: true) { CardActions { Button("Plan from now", action: day.planFromNow).buttonStyle(.cardAction(isMain: true)) } }
        }
        .onChange(of: spoken) { _, text in if let text { AccessibilityNotification.Announcement(text).post() } }
    }

    private var why: String? {
        switch day.phase {
        case .comparing: String(localized: "Comparing the valley stations…")
        case .noStart: String(localized: "Enter where you start from.")
        case .tooLate: String(localized: "You cannot be there by then. Try a later time.")
        case .failed(let why, _): why
        case .ready: nil
        }
    }
    /// What VoiceOver says of it, and when another station is on show.
    private var spoken: String? { day.chosen.map { "\(String(localized: "Go to")) \(SkiDayStore.name($0.valley))" } ?? why }
}

/// A sentence in place of the answer, or under it (`.sd-say`).
private struct SkiDaySaid: View {
    let text: Text
    var body: some View {
        text.type(16).foregroundStyle(Palette.ink2).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8).padding(.horizontal, 16).padding(.bottom, 20)
    }
}

/// A field with its name in it (`.sd-field`): the day, or by when; tapped, the system's picker.
private struct SkiDayTime: View {
    let label: LocalizedStringKey
    let date: Date, isDay: Bool
    let set: (Date) -> Void
    @State private var isOpen = false

    init(label: LocalizedStringKey, day: Date, set: @escaping (Date) -> Void) { (self.label, date, isDay, self.set) = (label, day, true, set) }
    init(label: LocalizedStringKey, time: Date, set: @escaping (Date) -> Void) { (self.label, date, isDay, self.set) = (label, time, false, set) }

    private var said: String {
        isDay ? date.formatted(Date.FormatStyle(locale: AppText.locale, calendar: SwissTime.calendar, timeZone: SwissTime.zone).day().month(.abbreviated).year()) : SwissTime.clock(date)
    }

    var body: some View {
        Button { isOpen = true } label: {
            VStack(alignment: .leading, spacing: 0) {
                Text(label).type(12, line: 16).foregroundStyle(Palette.ink3)
                Text(verbatim: said).type(16, line: 26).foregroundStyle(Palette.ink)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .padding(.leading, 14)
            .background(Palette.tonal, in: RoundedRectangle(cornerRadius: 12, style: .circular))
        }
        .buttonStyle(PressFade())
        .accessibilityElement(children: .combine)
        .popover(isPresented: $isOpen) {
            let picked = Binding { date } set: { set($0) }
            Group {
                if isDay {
                    DatePicker(selection: picked, in: SwissTime.calendar.startOfDay(for: AppClock.now)..., displayedComponents: .date) { Text(label) }.datePickerStyle(.graphical).frame(width: 320)
                } else {
                    DatePicker(selection: picked, displayedComponents: .hourAndMinute) { Text(label) }.datePickerStyle(.wheel).frame(width: 240)
                }
            }
            .labelsHidden()
            .environment(\.timeZone, SwissTime.zone)
            .environment(\.calendar, SwissTime.calendar)
            .padding(8)
            .presentationCompactAdaptation(.popover)
        }
    }
}

/// Which station to go to, and what goes with it.
private struct SkiDayPlan: View {
    let day: SkiDayStore, choice: SkiDayStore.Choice
    let toTop: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let ranked = day.ranked, others = ranked.filter { $0.id != choice.id }
        VStack(alignment: .leading, spacing: 0) {
            card(isBest: choice.id == ranked.first?.id)
            CardActions { Button("Show the journey") { open(day.journey(choice)) }.buttonStyle(.cardAction(isMain: true)) }
            CardFacts {
                lifts
                home
            }
            if day.isMissingSome { SkiDaySaid(text: Text("Not every station could be compared.")) }
            if !others.isEmpty {
                CardHeading("Other stations")
                ForEach(others) { c in
                    CardRow(name(c), line: Text("Leave \(SwissTime.clock(c.leave)) · at the lift \(SwissTime.clock(c.there)) · \(c.journey == nil ? String(localized: "on foot") : Self.changes(c.trip.changes))"),
                            isFirst: c.id == others.first?.id) {
                        day.pick(c.id)
                        toTop()
                    }
                }
            }
        }
        // (the best one's lift turned out to be closed)
        .onChange(of: choice.id) { _, _ in day.lookUpHome() }
    }

    private func name(_ c: SkiDayStore.Choice) -> Text { Text(verbatim: SkiDayStore.name(c.valley)) }
    private static func changes(_ n: Int) -> String { n == 0 ? String(localized: "direct") : n == 1 ? String(localized: "1 change") : String(localized: "\(n) changes") }

    private func card(isBest: Bool) -> some View {
        let j = choice.journey?.journey, stop = j.flatMap(SportTrip.lastStop), last = j?.parts.last?.walk
        return VStack(alignment: .leading, spacing: 0) {
            Text(isBest ? "Best station to go to" : "Go to").type(12, line: 16).foregroundStyle(Palette.ink3)
            name(choice).type(22, 700, line: 28).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 28) {
                figure("Leave", SwissTime.clock(choice.leave))
                figure("At the lift", SwissTime.clock(choice.there))
                figure(j == nil ? "On foot" : choice.trip.changes == 0 ? "Direct" : choice.trip.changes == 1 ? "1 change" : "\(choice.trip.changes) changes", SportText.minutes(choice.there.timeIntervalSince(choice.leave)))
            }
            .padding(.top, 10)
            if let j {
                WrapLayout(spacing: 6) {
                    ForEach(Array(j.rides.enumerated()), id: \.offset) { n, r in
                        if n > 0 { Icon(WebIcon.K.right, size: 14, line: 2).foregroundStyle(Palette.ink3) }
                        LineBadge(r.line, size: .small)
                    }
                }
                .padding(.top, 12)
            }
            if let stop {
                let walk = last.flatMap { $0.durationS >= 60 ? String(localized: "then \(SportText.minutes(Double($0.durationS))) on foot") : nil }
                Text(line: [stop.stopName, walk].compactMap { $0 }.joined(separator: " · ")).type(14, line: 19).foregroundStyle(Palette.ink2).padding(.top, 4)
            }
            if let told = day.closedAsOf(choice) { closed(SwissTime.clock(told.at), isRead: told.isRead).type(16, 600).foregroundStyle(Palette.alarm).padding(.top, 8) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .padding(.horizontal, 16)
    }

    private func closed(_ clock: String, isRead: Bool) -> Text { isRead ? Text("Closed when read at \(clock).") : Text("Closed as of \(clock).") }

    private func figure(_ label: LocalizedStringKey, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(label).type(12, line: 16).foregroundStyle(Palette.ink3)
            Text(verbatim: value).type(20, 700, line: 26).foregroundStyle(Palette.ink)
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    // MARK: The lifts

    @ViewBuilder private var lifts: some View {
        let icon = WebIcon.K.cable
        switch day.liftsNow {
        case nil: EmptyView()
        case .mayAsk: CardFact(icon, action: day.checkLifts) { both(Text("Check which lifts are open"), Text("Asks liftradar.eu.")) }
        case .asking: CardFact(icon) { both(Text("Which lifts are open"), Text("Looking it up…")) }
        case .unknown: CardFact(icon) { both(Text("Which lifts are open is not known here"), Text("Check with the resort before you go.")) }
        case .notYet(let at): CardFact(icon) { both(Text("Which lifts will be open is not known yet"), credit(at)) }
        case .known(let open, let closed, let isToday, let at): SkiDayLiftsFact(open: open, closed: closed, isToday: isToday, credit: credit(at))
        }
    }

    private func credit(_ t: LiftRadar.Told) -> Text { Text(line: LiftRadar.credit(t, SwissTime.clock(t.at))) }

    private func both(_ name: Text, _ line: Text) -> some View {
        Group { name.type(14.5, 700, line: 20); line.type(12, line: 16).foregroundStyle(Palette.ink3) }
    }

    // MARK: The way home

    @ViewBuilder private var home: some View {
        if let last = choice.wayHome {
            CardFact(WebIcon.K.nav, action: { open(day.journeyHome(choice)) }) {
                both(Text("Last way home: leave \(clock(last.start))"), Text("home \(clock(last.end)) · \(SportText.minutes(last.end - last.start)) · \(Self.changes(last.journey.transfers))"))
            }
        } else { CardFact(WebIcon.K.nav) { both(Text("Last way home"), noWayHome) } }
    }

    private var noWayHome: Text {
        switch choice.home {
        case .unasked, .asking: Text("Looking it up…")
        case .failed: Text("Could not be looked up right now.")
        case .known(_, canWalk: true): Text("You can walk home.")
        case .known: Text("None found that evening.")
        }
    }
    private func clock(_ s: Double) -> String { SwissTime.clock(Date(timeIntervalSince1970: s)) }

    /// The very journey said here, over this day: Back comes back to it.
    private func open(_ j: SharedJourney?) {
        guard let j else { return }
        app.journeys.open(planned: j)
        if app.detent == .full { app.detent = .mid }
    }
}

/// "3 of 5 lifts open", and which when it is opened (`.sd-lifts`).
private struct SkiDayLiftsFact: View {
    let open: [String], closed: [String], isToday: Bool, credit: Text
    #if DEBUG
    @State private var isOpen = OutdoorScenes.unfoldsLifts
    #else
    @State private var isOpen = false
    #endif
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        CardFact(WebIcon.K.cable) {
            Button { withAnimation(still ? nil : .easeInOut(duration: 0.2)) { isOpen.toggle() } } label: {
                HStack(spacing: 8) {
                    Group {
                        if isToday { Text("\(open.count) of \(open.count + closed.count) lifts open") } else { Text("\(open.count) of \(open.count + closed.count) lifts open today") }
                    }
                    .type(14.5, 700, line: 20)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Icon(WebIcon.K.right, size: 18, line: 2).foregroundStyle(Palette.ink3).rotationEffect(.degrees(isOpen ? 90 : 0))
                }
                .contentShape(Rectangle().inset(by: -12))
            }
            .buttonStyle(PressFade())
            .accessibilityValue(isOpen ? Text("Expanded") : Text("Collapsed"))
            if isOpen {
                names("Open:", open)
                names("Closed:", closed)
            }
            Group {
                if !isToday { Text("What opens on the day you go is not known yet.") }
                credit
            }
            .type(12, line: 16)
            .foregroundStyle(Palette.ink3)
        }
    }

    @ViewBuilder private func names(_ head: LocalizedStringKey, _ all: [String]) -> some View {
        if !all.isEmpty { Text("\(Text(head).font(.web(12)).foregroundStyle(Palette.ink3)) \(Text(line: all.joined(separator: " · ")))").padding(.vertical, 6) }
    }
}
