import SwiftUI

// MARK: What the pages share

/// A page's thought, very large at its top.
struct TourTitle: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    var size = 38.0
    @ScaledMetric(relativeTo: .largeTitle) private var scale = 1.0
    @Environment(TourPlace.self) private var place: TourPlace?
    @Environment(\.tourPage) private var page

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: size * min(scale, 1.6), weight: .bold)).tracking(-0.6)
                .accessibilityAddTraits(.isHeader).tourEnters(0)
            if let note { Text(note).font(.title3).foregroundStyle(.primary.opacity(0.78)).tourEnters(1) }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 60)
        .onGeometryChange(for: Double.self) { $0.size.height } action: { if let page { place?.words[page] = $0 } }
    }
}

/// Words over a picture: with very large text they can be scrolled.
struct TourWords<Words: View>: View {
    @ViewBuilder let words: Words

    var body: some View {
        ScrollView { words.padding(.bottom, 16) }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.hidden)
            .tourEdges()
    }
}

private struct TourEnters: ViewModifier {
    let order: Int
    @Environment(\.isTourPageOn) private var isOn
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .opacity(isOn ? 1 : 0)
            .blur(radius: isOn || still ? 0 : 9)
            .offset(y: isOn || still ? 0 : 20)
            .animation(
                isOn ? .smooth(duration: 0.6).delay(0.08 + Double(order) * 0.09) : .easeOut(duration: 0.2),
                value: isOn
            )
    }
}

private extension View {
    /// What does not fit gets softer over the dots and the button, and is nowhere in their way. (They stand under all pages, and are none of this list's bars: `BarRoom`.)
    func tourEdges() -> some View {
        softEdges().safeAreaBar(edge: .bottom, spacing: 0) { BarRoom(height: 1) }
    }
}

extension View {
    /// It comes into focus as its page opens, one thing after the other.
    func tourEnters(_ order: Int) -> some View {
        modifier(TourEnters(order: order))
    }
}

/// A page of the trip: its thought at the top, the film in the middle, and at the foot what the app shows there. On a small iPhone with very large text that counts, not the note.
private struct TourScene<Card: View>: View {
    let title: LocalizedStringKey
    var note: LocalizedStringKey?
    var size = 38.0
    let film: TourFilm?
    @ViewBuilder let card: Card

    var body: some View {
        ViewThatFits(in: .vertical) {
            content(title, note)
            content(title, nil)
            content(nil, nil)
        }
    }

    private func content(_ title: LocalizedStringKey?, _ note: LocalizedStringKey?) -> some View {
        VStack(spacing: 12) {
            if let title { TourTitle(title: title, note: note, size: size) }
            Spacer(minLength: 0)
            if let film, film.canStop { FilmButton(film: film).frame(maxWidth: .infinity, alignment: .trailing).padding(
                .trailing,
                16
            ) }
            card
        }
        .padding(.bottom, 10)
    }
}

/// Nothing plays that cannot be stopped.
private struct FilmButton: View {
    let film: TourFilm

    var body: some View {
        Button { film.toggle() } label: {
            Image(systemName: film.isPlaying ? "pause.fill" : film.isOver ? "arrow.counterclockwise" : "play.fill")
                .font(.system(size: 15, weight: .semibold)).contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44).contentShape(Circle())
                .contrastEdge(Circle())
                .glassEffect(.regular.interactive(), in: .circle)
        }
        .buttonStyle(.feltPlain)
        .accessibilityLabel(film.isPlaying ? "Pause" : film.isOver ? "Play again" : "Play")
    }
}

// MARK: The trip

/// The first page: the app's own world, and an invitation.
struct TourHello: View {
    let film: TourFilm?
    @State private var picksLanguage = false

    var body: some View {
        TourScene(title: "Let’s take a tour.", note: "Through Switzerland, with Santiago.", size: 52, film: film) {
            LanguageOfferLine { picksLanguage = true }.frame(maxWidth: .infinity, alignment: .leading).padding(
                .horizontal,
                24
            )
        }
        .sheet(isPresented: $picksLanguage) {
            NavigationStack {
                LanguageScreen()
                    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { picksLanguage = false } }
                    }
            }
        }
    }
}

/// "Where to?" fills itself, and what the search finds comes in under it; then the first of them is taken.
struct TourSearch: View {
    @Environment(\.isTourPageOn) private var isOn
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var typed = 0
    @State private var isTaken = false
    private static let word = TourTrips.there.name
    private var text: String { String(Self.word.prefix(typed)) }

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "Say where to.", note: "A place, a stop or an address.")
            Spacer(minLength: 16)
            VStack(spacing: 0) {
                field
                ForEach(Array(TourFinds.finds(for: text).enumerated()), id: \.offset) { i, find in
                    RowLabel(title: Text(verbatim: find.name), subtitle: find.modes, icon: SearchKind.station.icon)
                        .padding(.horizontal, 18)
                        .background { if i == 0,
                                         isTaken
                            {
                                RoundedRectangle(cornerRadius: 22, style: .continuous)
                                    .fill(Palette.accent.opacity(0.18)).padding(
                                        .horizontal,
                                        8
                                    ).transition(.opacity)
                            }
                        }
                        .id(find.name)
                        .transition(.opacity)
                }
            }
            .padding(.bottom, 10)
            .frame(maxWidth: 560)
            .glassEffect(.regular.tint(Palette.sheet.opacity(0.35)), in: .rect(cornerRadius: 32))
            .padding(.horizontal, 12)
            .padding(.bottom, 14)
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .tourEnters(2)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .combine)
        .task(id: isOn) { if isOn { await play() } }
    }

    private var field: some View {
        HStack(spacing: 12) {
            SantiagoPin().frame(width: 18, height: 24)
            HStack(spacing: 2) {
                if typed == 0 { Text("Where to?").foregroundStyle(.secondary) } else { Text(verbatim: text) }
                if typed > 0, !isTaken { RoundedRectangle(cornerRadius: 1).fill(Palette.accent).frame(
                    width: 2,
                    height: 24
                ) }
            }
            .font(.title3.weight(typed == 0 ? .regular : .semibold))
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, minHeight: 62)
        .padding(.top, 4)
    }

    /// Once: it types, and what it means is taken.
    private func play() async {
        guard !isTaken else { return }
        var waits = !still
        #if DEBUG
            if TourScreen.isDone { waits = false }
        #endif
        if waits {
            guard (try? await Task.sleep(for: .milliseconds(850))) != nil else { return }
            while typed < Self.word.count {
                withAnimation(.smooth(duration: 0.28)) { typed += 1 }
                guard (try? await Task.sleep(for: .milliseconds(typed == 1 ? 210 : typed == 6 ? 260 : 115))) != nil
                else { return }
            }
            guard (try? await Task.sleep(for: .milliseconds(450))) != nil else { return }
        }
        typed = Self.word.count
        withAnimation(.smooth(duration: 0.3)) { isTaken = true }
        if waits { Haptics.play(.select) }
    }
}

/// The next trains, as the app's own rows show them (`TourTrips`): when to leave comes first. They are laid while the page before is still on show, one after the other: to
/// build one takes a while, and here something moves.
struct TourLeave: View {
    let trip: TourTrips.Train
    @Environment(SettingsStore.self) private var store
    @Environment(\.isTourPageOn) private var isOn
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var shown = 0
    @State private var laid = 0
    @State private var rows: [JourneyRowModel] = []
    /// The minute they were made for: they say how long it is until one leaves.
    @State private var minute = 0

    var body: some View {
        VStack(spacing: 0) {
            TourTitle(title: "Know when to leave.", note: "Your walk is already included.")
            TourRows(rows: rows, minute: minute, laid: laid, shown: shown, still: still)
                .equatable()
                .frame(maxWidth: 560, maxHeight: .infinity, alignment: .bottom)
                .clipped()
                .padding(.bottom, 14)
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
        // (come back to later: the trip is another train's)
        .onChange(of: trip) { if !rows.isEmpty { make() } }
    }

    private func make() {
        let now = AppClock.now
        minute = Int(now.timeIntervalSince1970 / 60)
        rows = JourneyListModel.rows(
            TourTrips.journeys(with: trip, kmh: store.settings.walkKmh).map { JourneyTimeline(
                $0,
                destination: TourTrips.there.name,
                via: nil,
                extraMin: 0
            ) },
            SheetContext(now: now.timeIntervalSince1970)
        ).rows
    }

    /// Once: they come one after the other.
    private func play() async {
        guard shown == 0 else { return }
        if !rows.isEmpty, minute != Int(AppClock.now.timeIntervalSince1970 / 60) { make() }
        if !still { guard (try? await Task.sleep(for: .milliseconds(420))) != nil else { return } }
        // (whoever was here at once has them in a moment)
        while rows.isEmpty || laid < rows
            .count { guard (try? await Task.sleep(for: .milliseconds(50))) != nil else { return } }
        if still { shown = rows.count; return }
        for i in rows.indices {
            withAnimation(.spring(duration: 0.6, bounce: 0.18)) { shown = i + 1 }
            guard (try? await Task.sleep(for: .milliseconds(150))) != nil else { shown = rows.count; return }
        }
    }
}

/// The journeys of the page, as many as there is room for: the next one counts, the others stand back.
private struct TourRows: View, Equatable {
    let rows: [JourneyRowModel], minute: Int, laid: Int, shown: Int, still: Bool

    nonisolated static func == (a: Self, b: Self) -> Bool {
        (a.minute, a.laid, a.shown, a.still, a.rows.count) == (
            b.minute,
            b.laid,
            b.shown,
            b.still,
            b.rows.count
        )
    }

    var body: some View {
        WhatFits(spacing: 10) {
            ForEach(Array(rows.prefix(laid).enumerated()), id: \.element.id) { i, row in
                Row(row: row, minute: minute).equatable()
                    .opacity(shown <= i ? 0 : i == 0 ? 1 : 0.62)
                    .scaleEffect(i == 0 ? 1 : 0.96, anchor: .top)
                    .offset(y: shown > i || still ? 0 : 60)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 16)
    }

    private struct Row: View, Equatable {
        let row: JourneyRowModel, minute: Int

        nonisolated static func == (a: Self, b: Self) -> Bool {
            a.row.id == b.row.id && a.minute == b.minute
        }

        var body: some View {
            VStack(alignment: .leading, spacing: 10) {
                // (late in the day the next ones are tomorrow's)
                if let day = row.day { Text(verbatim: day).font(.subheadline.weight(.semibold)).padding(.leading, 6) }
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
            let top = tops.isEmpty ? 0 : end + spacing, bottom = top + v.sizeThatFits(ProposedViewSize(
                width: width,
                height: nil
            )).height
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
            v.place(
                at: CGPoint(x: bounds.minX, y: i < tops.count ? bounds.minY + tops[i] : bounds.minY + 5000),
                proposal: ProposedViewSize(width: bounds.width, height: nil)
            )
        }
    }
}

/// On foot to the train: the film goes along the line the map draws, and over it the guide says what it says on the way (`NowHead`).
struct TourWalk: View {
    let film: TourFilm?
    let trip: TourTrips.Train

    var body: some View {
        TourScene(title: "One step at a time.", note: "Big and clear, on foot and on board.", film: film) {
            if let film {
                NowHead(guidance: guidance(film))
                    .animation(.snappy(duration: 0.3), value: film.metres)
                    .dynamicTypeSize(...DynamicTypeSize.accessibility2)
                    .padding(20)
                    .frame(maxWidth: 560)
                    .glassEffect(.regular, in: .rect(cornerRadius: 32))
                    .padding(.horizontal, 12)
                    .tourEnters(2)
                    .onChange(of: film.card) {
                        if film.isPlaying { AccessibilityNotification.Announcement(guidance(film).spoken).post() }
                    }
            }
        }
    }

    private func guidance(_ film: TourFilm) -> Guidance {
        let isThere = film.card == .platform
        var g = Guidance(kind: .gps, action: isThere ? .wait : .walk, key: "tour-\(film.card)")
        (g.place, g.line, g.toward) = (
            Guidance.sign(.platform, trip.platform),
            ShownLine(category: "IC", number: "1", operator: "SBB"),
            trip.toward
        )
        (g.metres, g.leaves) = (isThere ? nil : film.metres, String(localized: "in \(isThere ? 2 : 4) min"))
        return g
    }
}

/// On board: the message to get off comes down from the top (`TourMessage`), and pushes the page's thought down.
struct TourRide: View {
    let film: TourFilm?
    let drop: Double

    var body: some View {
        TourScene(title: "Never miss your stop.", note: "You get a message before it.", film: film) { EmptyView() }
            .padding(.top, drop)
    }
}

/// The message as the iPhone shows it, in the words the app really sends (`TripReminders`).
struct TourMessage: View {
    let trip: TourTrips.Train

    private var words: (title: String, body: String) {
        let stop = TourTrips.there.name, line = "IC 1", time = SwissTime.clock(TourTrips.arrives(trip))
        return (String(localized: "Next stop: \(stop)"), String(localized: "Get off the \(line) at \(stop) (\(time))"))
    }
    var spoken: String { "\(words.title). \(words.body)" }

    var body: some View {
        let words = words
        HStack(spacing: 11) {
            if let icon = Self.icon { Image(uiImage: icon).resizable().frame(width: 40, height: 40).clipShape(.rect(
                cornerRadius: 9.5,
                style: .continuous
            )) }
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: words.title).fontWeight(.semibold)
                    Spacer(minLength: 0)
                    Text("now").font(.footnote).foregroundStyle(.secondary)
                }
                Text(verbatim: words.body).fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline)
        }
        .padding(.leading, 14).padding(.trailing, 16).padding(.vertical, 14)
        .frame(maxWidth: 520)
        .glassEffect(.regular.tint(Palette.sheet.opacity(0.45)), in: .rect(cornerRadius: 27))
        .padding(.horizontal, 8)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: spoken))
    }

    /// The app's icon, as iOS keeps it in the app.
    private static let icon: UIImage? = {
        let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
            first = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        return ((first?["CFBundleIconFiles"] as? [String])?.last ?? first?["CFBundleIconName"] as? String)
            .flatMap { UIImage(named: $0) }
    }()
}

/// The trip is over; what comes now is about whoever takes the next one.
struct TourArrived: View {
    let film: TourFilm?
    let trip: TourTrips.Train

    var body: some View {
        let time = SwissTime.clock(TourTrips.arrives(trip))
        TourScene(title: "You have arrived.", note: "\(TourTrips.there.name), \(time)", film: film) { EmptyView() }
    }
}

// MARK: One's own

/// A page with something to choose: the question at the top, the choices at the foot, where the thumb is.
private struct TourChoice<Choices: View>: View {
    let title: LocalizedStringKey, note: LocalizedStringKey
    @ViewBuilder let choices: Choices
    @State private var height = 0.0

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                TourTitle(title: title, note: note)
                Spacer(minLength: 24)
                VStack(alignment: .leading, spacing: 14) { choices }
                    .frame(maxWidth: 560)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity, minHeight: height)
        }
        .onGeometryChange(for: Double.self) { $0.size.height } action: { height = $0 }
        .scrollBounceBehavior(.basedOnSize)
        .scrollIndicators(.hidden)
        .tourEdges()
    }
}

private extension View {
    /// The ground of something to choose: glass, and in the accent once it is chosen.
    func tourTile(isOn: Bool = false, radius: CGFloat = 26) -> some View {
        foregroundStyle(isOn ? AnyShapeStyle(Palette.onAccent) : AnyShapeStyle(.primary))
            .contentShape(.rect(cornerRadius: radius))
            .glassEffect(
                isOn ? .regular.tint(Palette.accent).interactive() : .regular.interactive(),
                in: .rect(cornerRadius: radius)
            )
    }
}

/// What a choice is for, in one large figure that goes along with it.
private struct TourFigure: View {
    let figure: Text, note: Text

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            figure.font(.system(.largeTitle, weight: .bold)).monospacedDigit().contentTransition(.numericText())
            note.foregroundStyle(.secondary).monospacedDigit().contentTransition(.numericText())
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(20)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .accessibilityElement(children: .combine)
    }
}

/// Home and work, found with the app's own search.
struct TourPlaces: View {
    @Environment(SearchStore.self) private var search
    @State private var picking: SavedRole?
    #if DEBUG
        /// Which of the two is being looked for (scenes for pictures).
        static var picks: SavedRole?
    #endif

    var body: some View {
        TourChoice(title: "Where are you often?", note: "Then one tap takes you home, or to work.") {
            row(.home, AppSymbol.house).tourEnters(2)
            row(.work, "briefcase").tourEnters(3)
        }
        .sheet(item: $picking) { role in
            PlacePicker(end: .to, role: role) { place in
                if let p = place?.historyPlace, search.saved.setRole(role, p) { Haptics.play(.success) }
            }
            .presentationBackground(.thinMaterial) // (the page's picture goes on behind it, as softly as behind the words)
        }
        #if DEBUG
        .task { if let role = Self.picks { Self.picks = nil; try? await Task.sleep(for: .seconds(1)); picking = role } }
        #endif
    }

    private func row(_ role: SavedRole, _ symbol: String) -> some View {
        let saved = search.saved.get(role)?.p.searchResult
        return Button { picking = role } label: {
            HStack(spacing: 16) {
                Image(symbol: saved == nil ? symbol : symbol + ".fill").font(.title2).rowSymbol(width: 32)
                VStack(alignment: .leading, spacing: 2) {
                    Text(role == .home ? "Home" : "Work").font(.title3.weight(.semibold))
                    if let saved {
                        Text(verbatim: saved.title).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                    }
                }
                Spacer(minLength: 8)
                if saved == nil { Text("Add").font(.body.weight(.medium)).foregroundStyle(Palette.accentInk) }
            }
            .padding(.horizontal, 20).padding(.vertical, 18)
            .frame(maxWidth: .infinity, minHeight: 82, alignment: .leading)
            .tourTile()
        }
        .buttonStyle(.feltPlain)
    }
}

/// How fast, and over which stairs. What the pace is for is seen at once: when to leave for the next train.
struct TourPace: View {
    let trip: TourTrips.Train
    @Environment(SettingsStore.self) private var store

    var body: some View {
        let kmh = store.settings.walkKmh
        TourChoice(title: "How do you walk?", note: "It decides when you have to leave.") {
            TourFigure(
                figure: Text("Leave at \(SwissTime.clock(TourTrips.leave(for: trip, kmh: kmh)))"),
                note: Text("\(TourTrips.walk(kmh: kmh)) min on foot, for the train at \(SwissTime.clock(trip.leaves))")
            )
            .tourEnters(2)
            WrapLayout(spacing: 10, lineSpacing: 10) {
                ForEach([(LocalizedStringKey("Slow"), 3.0), ("Normal", 4.7), ("Fast", 6.5)], id: \.1) { name, pace in
                    choice(name, Settings.nearestPreset(kmh).kmh == pace) { store.settings.walkKmh = pace }
                }
            }
            .tourEnters(3)
            Text("Stairs and access").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                .padding(.top, 18).tourEnters(4)
            WrapLayout(spacing: 10, lineSpacing: 10) {
                ForEach(
                    [(LocalizedStringKey("No problem"), AccessChoice.any), ("Fewer", .fewer), ("No stairs", .stepFree),
                     (
                         "Wheelchair",
                         .wheelchair
                     )],
                    id: \.1
                ) { name, access in
                    choice(name, AccessChoice(store.settings) == access) { access.apply(to: &store.settings) }
                }
            }
            .tourEnters(5)
        }
    }

    private func choice(_ title: LocalizedStringKey, _ on: Bool, _ choose: @escaping () -> Void) -> some View {
        Button { withAnimation(.snappy(duration: 0.3)) { choose() } } label: {
            Text(title).font(.body.weight(.medium)).padding(.horizontal, 20).frame(minHeight: 50).tourTile(
                isOn: on,
                radius: 25
            )
        }
        .buttonStyle(.feltPlain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The travelcard, and what the trip costs with it, as the app says it over its ticket button (`FareQuote`). Nobody's is filled in that nobody said.
struct TourTicket: View {
    @Environment(FareStore.self) private var fares

    var body: some View {
        TourChoice(title: "Do you have a travelcard?", note: "Then you see your own prices.") {
            if let price = FareQuote.shown(TourTrips.fare, last: nil, card: fares.profile.travelcard) {
                TourFigure(
                    figure: Text(verbatim: price.price),
                    note: Text(line: [TourTrips.from.name + " → " + TourTrips.there.name, price.rate]
                        .filter { !$0.isEmpty }.joined(separator: "\n"))
                ).tourEnters(2)
            }
            ForEach(Array(Travelcard.allCases.enumerated()), id: \.element) { i, card in
                let isOn = fares.profile.travelcard == card
                Button { withAnimation(.snappy(duration: 0.3)) { fares.setTravelcard(card) } } label: {
                    HStack {
                        Text(card.label).font(.title3.weight(.semibold))
                        Spacer(minLength: 8)
                        if isOn {
                            Image(systemName: "checkmark").font(.headline).transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(.horizontal, 22)
                    .frame(maxWidth: .infinity, minHeight: 72)
                    .tourTile(isOn: isOn)
                }
                .buttonStyle(.feltPlain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
                .tourEnters(3 + i)
            }
        }
    }
}

/// Light, dark or as the iPhone: the whole app goes over to it at once, and the tour with it.
struct TourLook: View {
    @Environment(SettingsStore.self) private var store

    var body: some View {
        TourChoice(title: "Light or dark?", note: "The map changes with it.") {
            HStack(spacing: 14) {
                look("Light", "light")
                look("Dark", "dark")
            }
            .tourEnters(2)
            let isOn = store.settings.appearance == "system"
            Button { store.settings.appearance = "system" } label: {
                HStack {
                    Text("Same as the iPhone").font(.body.weight(.semibold))
                    Spacer(minLength: 8)
                    if isOn { Image(systemName: "checkmark").font(.headline) }
                }
                .padding(.horizontal, 22)
                .frame(maxWidth: .infinity, minHeight: 60)
                .tourTile(isOn: isOn)
            }
            .buttonStyle(.feltPlain)
            .accessibilityAddTraits(isOn ? .isSelected : [])
            .tourEnters(3)
        }
    }

    private func look(_ title: LocalizedStringKey, _ look: String) -> some View {
        let isOn = store.settings.appearance == look
        return Button { store.settings.appearance = look } label: {
            VStack(spacing: 12) {
                TourPicture(TourStill.name(.stmoritz, isDark: look == "dark"), .small)
                    .aspectRatio(0.74, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 28, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(
                        isOn ? AnyShapeStyle(Palette.accent) : AnyShapeStyle(.primary.opacity(0.14)),
                        lineWidth: isOn ? 4 : 1
                    ) }
                Text(title).font(.body.weight(.semibold))
                    .foregroundStyle(isOn ? AnyShapeStyle(Palette.accentInk) : AnyShapeStyle(.primary))
            }
            .contentShape(.rect(cornerRadius: 28))
        }
        .buttonStyle(.feltPlain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
