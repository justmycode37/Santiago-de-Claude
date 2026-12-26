import SwiftUI

/// A page's thought, very large at its top.
struct TourTitle: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(.largeTitle, weight: .bold)).accessibilityAddTraits(.isHeader)
            if let note { Text(note).font(.title3).foregroundStyle(.secondary) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 64)
    }
}

/// Words over a picture: with very large text they can be scrolled.
struct TourWords<Words: View>: View {
    @ViewBuilder let words: Words

    var body: some View { ScrollView { words.padding(.bottom, 16) }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden).softEdges() }
}

/// The name over the city, and in one sentence what the app does.
struct TourHello: View {
    let place: TourPlace
    @State private var picksLanguage = false
    @ScaledMetric(relativeTo: .largeTitle) private var size = 56.0

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TourCredit().padding(.bottom, 2)
            Text(verbatim: "Santiago").font(.system(size: min(size, 84), weight: .bold)).tracking(-1.2).lineLimit(1).minimumScaleFactor(0.5).accessibilityAddTraits(.isHeader)
            Text("Knows when to leave, and takes you there.").font(.title2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            LanguageOfferLine { picksLanguage = true }
        }
        .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { place.top = $0 }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.horizontal, 24)
        .padding(.bottom, 14)
        .sheet(isPresented: $picksLanguage) {
            NavigationStack {
                LanguageScreen().toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { picksLanguage = false } } }
            }
        }
    }
}

/// "Where to?" fills itself, and the journeys come in: the app's own rows, with real trains (`TourTrips`). They are laid while the page before is still on show, one after the
/// other: to build one takes a while, and here something moves.
struct TourSearch: View {
    /// It is the page on show.
    let isOn: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var typed = 0
    @State private var shown = 0
    @State private var laid = 0
    @State private var rows: [JourneyRowModel] = []
    /// The minute they were made for: they say how long it is until they leave.
    @State private var minute = 0
    private static let word = TourTrips.there.name

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "Say where to.")
            TourRows(rows: rows, minute: minute, laid: laid, shown: shown, still: still)
                .equatable()
                .frame(maxHeight: .infinity, alignment: .bottom)
                .clipped()
            field
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .task {
            // (not in the moments in which the tour comes in)
            guard (try? await Task.sleep(for: .milliseconds(isOn ? 0 : 900))) != nil else { return }
            make()
            while laid < rows.count {
                laid += 1
                guard (try? await Task.sleep(for: .milliseconds(120))) != nil else { return }
            }
        }
        .task(id: isOn) { if isOn { await play() } }
    }

    private func make() {
        let now = AppClock.now
        minute = Int(now.timeIntervalSince1970 / 60)
        rows = JourneyListModel.rows(TourTrips.journeys(now: now).map { JourneyTimeline($0, destination: Self.word, via: nil, extraMin: 0) }, SheetContext(now: now.timeIntervalSince1970)).rows
    }

    private var field: some View {
        HStack(spacing: 12) {
            SantiagoPin().frame(width: 18, height: 24)
            HStack(spacing: 2) {
                if typed == 0 { Text("Where to?").foregroundStyle(.secondary) } else { Text(verbatim: String(Self.word.prefix(typed))) }
                if typed > 0, typed < Self.word.count { RoundedRectangle(cornerRadius: 1).fill(Palette.accent).frame(width: 2, height: 24) }
            }
            .font(.title3)
            Spacer(minLength: 0)
        }
        .padding(.leading, 18)
        .frame(maxWidth: .infinity, minHeight: 54)
        .glassEffect(.regular.tint(Palette.sheet.opacity(0.4)), in: .rect(cornerRadius: 27))
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    /// Once: it types, and the journeys come one after the other.
    private func play() async {
        guard shown == 0 else { return }
        if !rows.isEmpty, minute != Int(AppClock.now.timeIntervalSince1970 / 60) { make() }
        if !still {
            guard (try? await Task.sleep(for: .milliseconds(500))) != nil else { return }
            while typed < Self.word.count {
                typed += 1
                guard (try? await Task.sleep(for: .milliseconds(typed == 1 ? 190 : 105))) != nil else { return }
            }
            guard (try? await Task.sleep(for: .milliseconds(250))) != nil else { return }
        }
        typed = Self.word.count
        // (whoever was here at once has them in a moment)
        while rows.isEmpty || laid < rows.count { guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return } }
        if still { shown = rows.count; return }
        for i in rows.indices {
            withAnimation(.smooth(duration: 0.5)) { shown = i + 1 }
            guard (try? await Task.sleep(for: .milliseconds(140))) != nil else { shown = rows.count; return }
        }
    }
}

/// The journeys of the page, as many as there is room for. Not drawn again with each letter that is typed.
private struct TourRows: View, Equatable {
    let rows: [JourneyRowModel], minute: Int, laid: Int, shown: Int, still: Bool

    nonisolated static func == (a: Self, b: Self) -> Bool { (a.minute, a.laid, a.shown, a.still, a.rows.count) == (b.minute, b.laid, b.shown, b.still, b.rows.count) }

    var body: some View {
        WhatFits(spacing: 10) {
            ForEach(Array(rows.prefix(laid).enumerated()), id: \.element.id) { i, row in
                Row(row: row, minute: minute).equatable()
                    .opacity(shown > i ? 1 : 0).offset(y: shown > i || still ? 0 : 26)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 16)
    }

    private struct Row: View, Equatable {
        let row: JourneyRowModel, minute: Int

        nonisolated static func == (a: Self, b: Self) -> Bool { a.row.id == b.row.id && a.minute == b.minute }

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                // (late in the day the next ones are tomorrow's)
                if let day = row.day { Text(verbatim: day).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary) }
                JourneyRow(row: row)
            }
        }
    }
}

/// One below the other, from the first on, as many as the height has room for; the others lie far below, out of sight. (`ViewThatFits` would build them once for each number.)
private struct WhatFits: Layout {
    let spacing: CGFloat

    /// Where each that fits begins, and how high they are together.
    private func lay(_ width: CGFloat?, _ height: CGFloat?, _ views: Subviews) -> (tops: [CGFloat], height: CGFloat) {
        var tops: [CGFloat] = [], end: CGFloat = 0
        for v in views {
            let top = tops.isEmpty ? 0 : end + spacing, bottom = top + v.sizeThatFits(ProposedViewSize(width: width, height: nil)).height
            if let height, bottom > height + 0.5 { break }
            tops.append(top)
            end = bottom
        }
        return (tops, end)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 320, height: lay(proposal.width, proposal.height, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let tops = lay(bounds.width, bounds.height, subviews).tops
        for (i, v) in subviews.enumerated() {
            v.place(at: CGPoint(x: bounds.minX, y: i < tops.count ? bounds.minY + tops[i] : bounds.minY + 5000), proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }
}

/// The journey under way, said as the guide says it (`NowHead`): the train and its door, off at the right moment, across the platform, there.
struct TourGuide: View {
    let film: TourFilm?
    @State private var trip = TourTrips.filmed(on: AppClock.now)

    var body: some View {
        // (on a small iPhone with very large text what the guide says counts, not the title)
        ViewThatFits(in: .vertical) {
            content(isTitled: true)
            content(isTitled: false)
        }
    }

    private func content(isTitled: Bool) -> some View {
        VStack(spacing: 10) {
            if isTitled { TourTitle(title: "It takes you there.") }
            Spacer(minLength: 0)
            if let film {
                HStack(alignment: .bottom) { TourCredit(); Spacer(minLength: 8); button(film) }.padding(.leading, 24).padding(.trailing, 16)
                NowHead(guidance: guidance(film.card))
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .padding(20)
                    .glassEffect(.regular, in: .rect(cornerRadius: 32))
                    .padding(.horizontal, 12)
                    .onChange(of: film.card) { _, now in if film.isPlaying { AccessibilityNotification.Announcement(guidance(now).spoken).post() } }
            }
        }
    }

    private func button(_ film: TourFilm) -> some View {
        Button { film.toggle() } label: {
            Image(systemName: film.isPlaying ? "pause.fill" : film.isOver ? "arrow.counterclockwise" : "play.fill")
                .font(.system(size: 17, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                .frame(width: 46, height: 46).contentShape(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.feltPlain)
        .accessibilityLabel(film.isPlaying ? "Pause" : film.isOver ? "Play again" : "Play")
    }

    private func guidance(_ card: TourCard) -> Guidance {
        func g(_ action: Guidance.Action, _ change: (inout Guidance) -> Void) -> Guidance {
            var g = Guidance(kind: .gps, action: action, key: "tour-\(card)")
            change(&g)
            return g
        }
        let first = ShownLine(category: "IC", number: "3", operator: "SBB"), second = ShownLine(category: "IR", number: "38", operator: "RhB"), chur = TourTrips.change.name, there = TourTrips.there.name
        return switch card {
        case .platform:
            g(.walk) { ($0.place, $0.line, $0.toward, $0.leaves, $0.cue) = (Guidance.sign(.platform, trip.platform), first, chur, String(localized: "in \(6) min"), String(localized: "Get on at the nearest door · sector \("D")")) }
        case .train: g(.ride) { ($0.place, $0.line, $0.arrivesAt) = (chur, first, trip.change) }
        case .getOff: g(.alight) { ($0.place, $0.line, $0.alight, $0.arrivesAt) = (chur, first, true, trip.change) }
        case .change:
            g(.walk) { ($0.place, $0.line, $0.toward, $0.leaves, $0.cue) = (Guidance.sign(.platform, "10"), second, there, String(localized: "in \(6) min"), String(localized: "Change at the same platform")) }
        case .mountains: g(.ride) { ($0.place, $0.line, $0.arrivesAt) = (there, second, trip.arrives) }
        case .there: g(.arrived) { $0.second = there }
        }
    }
}

/// Whose land and houses the film shows, as on the map (`MapCredit`).
struct TourCredit: View {
    var body: some View {
        Text(verbatim: "© swisstopo, OpenStreetMap").font(.caption2).foregroundStyle(.primary.opacity(0.85)).lineLimit(1).minimumScaleFactor(0.7)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            // (a haze of its own: rails, trees and rock pass under it)
            .background { Capsule().fill(Palette.sheet.opacity(0.75)).blur(radius: 7).padding(.horizontal, -9).padding(.vertical, -5) }
    }
}

extension View {
    /// The credit at the foot of a page that lies over a picture out of the film.
    func tourCredit() -> some View {
        safeAreaInset(edge: .bottom, alignment: .leading, spacing: 0) { TourCredit().padding(.leading, 24).padding(.bottom, 12) }
    }
}

/// The tabs, learnt by sliding: at the end of them the app suggests where to go. (When to leave: `TourTrips.chillon`.)
struct TourExplore: View {
    let tab: AppPage
    @ScaledMetric(relativeTo: .largeTitle) private var size = 46.0

    var body: some View {
        ZStack(alignment: .topLeading) {
            if tab == .explore { idea.transition(.opacity) } else {
                TourWords { TourTitle(title: "No plan yet?", note: "Slide along the tabs to the signposts for ideas.") }.tourCredit().transition(.opacity)
            }
        }
    }

    /// As the page has it: a photo, a name, one line, when to leave.
    private var idea: some View {
        let trip = TourTrips.chillon(after: AppClock.now)
        return VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "Château de Chillon").font(.system(size: min(size, 62), weight: .bold)).tracking(-0.6).lineLimit(1).minimumScaleFactor(0.5).accessibilityAddTraits(.isHeader)
            Text("A castle in the lake, the Alps behind it").font(.title3).fixedSize(horizontal: false, vertical: true)
            Text("Leave Zürich \(trip.leaves) · there \(trip.arrives)").font(.headline)
                .padding(.horizontal, 18).padding(.vertical, 12)
                .glassEffect(.regular.tint(.black.opacity(0.35)), in: .capsule)
                .padding(.top, 8)
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.horizontal, 24)
        .padding(.bottom, 18)
    }
}

/// Home and work, found with the app's own search.
struct TourPlaces: View {
    @Environment(SearchStore.self) private var search
    @State private var picking: SavedRole?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                TourTitle(title: "Where are you often?", note: "Then one tap takes you home, or to work.").padding(.horizontal, -24).padding(.bottom, 14)
                row(.home, AppSymbol.house)
                row(.work, "briefcase")
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .softEdges()
        .sheet(item: $picking) { role in
            PlacePicker(end: .to, role: role) { place in
                if let p = place?.historyPlace, search.saved.setRole(role, p) { Haptics.play(.success) }
            }
        }
    }

    private func row(_ role: SavedRole, _ symbol: String) -> some View {
        let saved = search.saved.get(role)?.p.searchResult
        return Button { picking = role } label: {
            HStack(spacing: 16) {
                Image(symbol: saved == nil ? symbol : symbol + ".fill").font(.title2).frame(width: 32).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(role == .home ? "Home" : "Work").font(.title3.weight(.semibold))
                    if let saved { Text(verbatim: saved.title).foregroundStyle(.secondary).multilineTextAlignment(.leading) }
                }
                Spacer(minLength: 8)
                if saved == nil { Text("Add").font(.body.weight(.medium)).foregroundStyle(Palette.accentInk) }
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, minHeight: 76, alignment: .leading)
            .background(Palette.quiet, in: .rect(cornerRadius: 26, style: .continuous))
            .contentShape(.rect(cornerRadius: 26))
        }
        .buttonStyle(.feltPlain)
    }
}

/// What changes the journeys and their prices. What nobody touches stays as it is: of the travelcards none is filled until one is chosen.
struct TourTravel: View {
    @Environment(SettingsStore.self) private var store
    @Environment(FareStore.self) private var fares

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                TourTitle(title: "How do you travel?", note: "All of it can wait. It is in Settings too.").padding(.horizontal, -24)
                question("Travelcard") {
                    ForEach(Travelcard.allCases) { card in choice(card.label, fares.profile.travelcard == card) { fares.setTravelcard(card) } }
                }
                question("Walking pace") {
                    ForEach([(LocalizedStringKey("Slow"), 3.0), ("Normal", 4.7), ("Fast", 6.5)], id: \.1) { name, kmh in
                        choice(name, Settings.nearestPreset(store.settings.walkKmh).kmh == kmh) { store.settings.walkKmh = kmh }
                    }
                }
                question("Stairs") {
                    ForEach([(LocalizedStringKey("No problem"), AccessChoice.any), ("Fewer", .fewer), ("No stairs", .stepFree), ("Wheelchair", .wheelchair)], id: \.1) { name, access in
                        choice(name, AccessChoice(store.settings) == access) { access.apply(to: &store.settings) }
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 24)
        }
        .scrollBounceBehavior(.basedOnSize)
        .softEdges()
    }

    private func question(_ title: LocalizedStringKey, @ViewBuilder _ choices: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
            WrapLayout(spacing: 10, lineSpacing: 10) { choices() }
        }
    }

    private func choice(_ title: LocalizedStringKey, _ on: Bool, _ choose: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy(duration: 0.2)) { choose() } } label: {
            Text(title).font(.body.weight(.medium)).padding(.horizontal, 20).frame(minHeight: 48)
                .foregroundStyle(on ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(.primary))
                .background(on ? Palette.accent : Palette.quiet, in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.feltPlain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}
