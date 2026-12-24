import SwiftUI

/// "Ski day" (src/extensions/ski/day-sheet.ts): the ski areas, the nearest first. One that is tapped is the day there (`SkiDayScreen`).
struct SkiAreasScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(Outdoors.self) private var outdoors
    @FocusState private var isTyping: Bool

    var body: some View {
        @Bindable var store = outdoors.skiDay
        let areas = store.areas(mapCentre: SportPoint(app.map.center))
        ScrollView {
            VStack(spacing: 0) {
                CardField("Search ski areas", text: $store.query, isTyping: $isTyping).padding(.top, 4).padding(.horizontal, 16).padding(.bottom, 10)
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

    private var store: SkiDayStore { outdoors.skiDay }
    /// Places are suggested for where from: only they show then.
    private var suggests: Bool { isTyping && start?.isDone == true && !typed.isEmpty && typed != store.start?.title }

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    from.id("top")
                    if suggests { hits } else {
                        HStack(spacing: 8) {
                            SkiDayTime(label: "Day", day: store.by) { store.setBy($0) }
                            SkiDayTime(label: "At the lift by", time: store.by) { store.setBy($0) }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 10)
                        answer { withAnimation { scroll.scrollTo("top") } }
                    }
                }
            }
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.immediately)
        .sheetHead {
            SheetHeader(Text(verbatim: store.area?.name ?? ""), back: SheetBack("All ski areas") { app.close(.skiDay(id)) }, onClose: { app.close(.skiDay(nil)) })
        }
        .accessibilityAction(.escape) { app.close(.skiDay(id)) }
        .onAppear(perform: show)
        .onChange(of: isTyping) { _, typing in
            store.isTypingStart = typing && !typed.isEmpty
            if typing { app.detent = .full } else { typed = store.start?.title ?? "" }
        }
        .onChange(of: typed, type)
        .onChange(of: store.start?.title) { _, title in typed = title ?? "" }
    }

    /// Also when it is back from a journey: the map shows the area again.
    private func show() {
        if store.area?.id != id, let a = outdoors.ski.areas.first(where: { $0.id == id }) { store.show(a) }
        typed = store.start?.title ?? ""
        if let box = store.area?.box { app.map.fit([SportPoint(box.west, box.south), SportPoint(box.east, box.north)].map(\.coordinate), maxZoom: 15, padding: 20) }
    }

    // MARK: Where from

    private var from: some View {
        CardField(outdoors.ski.position != nil ? "Your location" : "Where from?", label: "From", text: $typed, isTyping: $isTyping, leading: 44, promptColor: Palette.ink)
            .overlay(alignment: .leading) { Icon(.pin(.from), width: 18, height: 22).padding(.leading, 14).allowsHitTesting(false) }
            .onSubmit { if let first = start?.results.first, suggests { pick(first) } }
            .padding(.top, 4)
            .padding(.horizontal, 16)
    }

    private func type(_ old: String, _ new: String) {
        guard isTyping else { return }
        let text = new.trimmingCharacters(in: .whitespacesAndNewlines)
        store.isTypingStart = !text.isEmpty
        if text.isEmpty {
            start?.stop()
            if store.start != nil || store.plan == nil && outdoors.ski.position != nil { store.setStart(nil) }
            return
        }
        if start == nil { start = search.makeSession(.from) }
        start?.type(text)
    }

    private func pick(_ r: SearchResult) {
        start?.stop()
        isTyping = false
        store.setStart(SportTripPlace(r.appPlace))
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

    // MARK: The answer

    @ViewBuilder private func answer(_ toTop: @escaping () -> Void) -> some View {
        switch store.phase {
        case .idle: EmptyView()
        case .comparing: say(Text("Comparing the valley stations…"))
        case .said(let text, let canLeaveNow):
            say(Text(verbatim: text))
            if canLeaveNow { CardActions { Button("Plan from now") { store.compare(soonest: true) }.buttonStyle(.cardAction(isMain: true)) } }
        case .planned:
            if let plan = store.plan, let c = store.shown { SkiDayPlan(store: store, plan: plan, choice: c, toTop: toTop) }
        }
    }

    private func say(_ text: Text) -> some View { SkiDaySaid(text: text) }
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
    let store: SkiDayStore, plan: SkiDayStore.Plan, choice: SkiDay.Choice
    let toTop: () -> Void
    @Environment(AppModel.self) private var app

    var body: some View {
        let ranked = store.ranked, others = ranked.filter { $0.id != choice.id }
        VStack(alignment: .leading, spacing: 0) {
            card(isBest: choice.id == ranked.first?.id)
            CardActions { Button("Show the journey") { open(store.journeyThere) }.buttonStyle(.cardAction(isMain: true)) }
            CardFacts {
                lifts
                home
            }
            if plan.isPartial { SkiDaySaid(text: Text("Not every station could be compared.")) }
            if !others.isEmpty {
                CardHeading("Other stations")
                ForEach(others) { c in
                    let t = store.times(c)
                    CardRow(name(c), line: Text("Leave \(clock(t.leave)) · at the lift \(clock(t.arrive)) · \(c.trip.journey == nil ? String(localized: "on foot") : Self.changes(c.trip.changes))"),
                            isFirst: c.id == others.first?.id) {
                        store.pick(c)
                        toTop()
                    }
                }
            }
        }
        // (another station: tapped, or the best one's lift turned out to be closed)
        .task(id: choice.id) { store.lookUpHome() }
    }

    private func clock(_ s: Double) -> String { SwissTime.clock(Date(timeIntervalSince1970: s)) }
    private func name(_ c: SkiDay.Choice) -> Text { Text(verbatim: SkiDayStore.place(c.valley, plan.area).title) }
    private static func changes(_ n: Int) -> String { n == 0 ? String(localized: "direct") : n == 1 ? String(localized: "1 change") : String(localized: "\(n) changes") }

    private func card(isBest: Bool) -> some View {
        let t = store.times(choice), j = choice.trip.journey, stop = j.flatMap(SportTrip.lastStop), last = j?.parts.last?.walk
        return VStack(alignment: .leading, spacing: 0) {
            Text(isBest ? "Best station to go to" : "Go to").type(12, line: 16).foregroundStyle(Palette.ink3)
            name(choice).type(22, 700, line: 28).foregroundStyle(Palette.ink).accessibilityAddTraits(.isHeader)
            HStack(alignment: .top, spacing: 28) {
                figure("Leave", clock(t.leave))
                figure("At the lift", clock(t.arrive))
                figure(j == nil ? "On foot" : choice.trip.changes == 0 ? "Direct" : choice.trip.changes == 1 ? "1 change" : "\(choice.trip.changes) changes", SportText.minutes(t.arrive - t.leave))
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
            if let since = store.closedSince(choice) { Text("Closed as of \(SwissTime.clock(since)).").type(16, 600).foregroundStyle(Palette.alarm).padding(.top, 8) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 8)
        .padding(.horizontal, 16)
    }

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
        switch store.lifts {
        case .ask: CardFact(icon, action: store.checkLifts) { both(Text("Check which lifts are open"), Text("Asks liftradar.eu.")) }
        case .looking: CardFact(icon) { both(Text("Which lifts are open"), Text("Looking it up…")) }
        case .unknown: CardFact(icon) { both(Text("Which lifts are open is not known here"), Text("Check with the resort before you go.")) }
        case .notYet(let at): CardFact(icon) { both(Text("Which lifts will be open is not known yet"), credit(at)) }
        case .known(let open, let closed, let isThatDay, let at): SkiDayLifts(open: open, closed: closed, isThatDay: isThatDay, credit: credit(at))
        }
    }

    private func credit(_ at: Date) -> Text { Text(line: "infosnow via LiftRadar · \(SwissTime.clock(at))") }

    private func both(_ name: Text, _ line: Text) -> some View {
        Group { name.type(14.5, 700, line: 20); line.type(12, line: 16).foregroundStyle(Palette.ink3) }
    }

    // MARK: The way home

    @ViewBuilder private var home: some View {
        switch store.home {
        case .last(let j):
            let t = SkiDayStore.times(j)
            CardFact(WebIcon.K.nav, action: { open(store.journeyHome) }) {
                both(Text("Last way home: leave \(clock(t.leave))"), Text("home \(clock(t.arrive)) · \(SportText.minutes(t.arrive - t.leave)) · \(Self.changes(j.transfers))"))
            }
        case .looking: CardFact(WebIcon.K.nav) { both(Text("Last way home"), Text("Looking it up…")) }
        case .failed: CardFact(WebIcon.K.nav) { both(Text("Last way home"), Text("Could not be looked up right now.")) }
        case .walk: CardFact(WebIcon.K.nav) { both(Text("Last way home"), Text("You can walk home.")) }
        case .noneFound: CardFact(WebIcon.K.nav) { both(Text("Last way home"), Text("None found that evening.")) }
        }
    }

    /// The very journey said here, over this day: Back comes back to it.
    private func open(_ j: SharedJourney?) {
        guard let j else { return }
        app.journeys.open(kept: j, exactly: true)
        if app.detent == .full { app.detent = .mid }
    }
}

/// "3 of 5 lifts open", and which when it is opened (`.sd-lifts`).
private struct SkiDayLifts: View {
    let open: [String], closed: [String], isThatDay: Bool, credit: Text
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
                        if isThatDay { Text("\(open.count) of \(open.count + closed.count) lifts open") } else { Text("\(open.count) of \(open.count + closed.count) lifts open today") }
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
                if !isThatDay { Text("What opens on the day you go is not known yet.") }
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
