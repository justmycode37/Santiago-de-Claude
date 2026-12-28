import SwiftUI

/// The tour: through the country, and then one trip from Bern to Zürich as a film (`TourFilm`), with the app's own words over it, and after it what makes the app one's own (docs/tour.md). The pages
/// lie side by side and are swiped or gone through with the button at their foot.
struct TourScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LocationService.self) private var location
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.colorScheme) private var scheme
    @State private var pages: [TourPage] = []
    @State private var page: TourPage?
    @State private var film: TourFilm?
    @State private var place = TourPlace()
    /// The train every page is about.
    @State private var trip = TourTrips.trip(after: AppClock.now)
    /// The message to get off has come, and how high it is.
    @State private var isTold = false
    @State private var messageHeight = 76.0
    @State private var isIn = false
    @State private var isLeaving = false

    /// Where it opens (scenes for pictures).
    static var firstPage: TourPage?
    #if DEBUG
        /// The moment of the film, and what a page does by itself is done.
        static var moment: Double?, isDone = false
        /// It goes on by itself, for a recording.
        static var plays = false
    #endif

    private var now: TourPage { page ?? .hello }

    var body: some View {
        ZStack {
            TourGround(place: place, pages: pages, film: film, drop: drop)
            sideBySide
        }
        // (VoiceOver goes from the top down: the message and the way out come before the page)
        .onGeometryChange(for: Double.self) { $0.safeAreaInsets.top } action: { place.top = $0 }
        .environment(place)
        .overlay(alignment: .top) { head.accessibilityElement(children: .contain).accessibilitySortPriority(1) }
        .accessibilityElement(children: .contain)
        .opacity(isIn ? 1 : 0)
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .accessibilityAction(.escape) { leave() }
        .onAppear(perform: open)
        .onChange(of: page) { was, to in if was != nil, let to { turned(to) } }
        .onChange(of: location.authorization) { _, to in if to != .notDetermined, !isLeaving { answered() } }
        .task(id: now) { await tell() }
        .onDisappear {
            film?.strike()
            film = nil
            TourStill.forget()
        }
    }

    // MARK: The pages

    private var sideBySide: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(pages) { p in
                    content(p)
                        // (a page too tall for a small iPhone with large text must not push the head and the button off the screen)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
                        .containerRelativeFrame(.horizontal)
                        .environment(\.isTourPageOn, isIn && p == now)
                        .environment(\.tourPage, p)
                        .accessibilityHidden(p != now)
                        .id(p)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Double.self) {
            $0.containerSize.width > 0 ? $0.contentOffset.x / $0.containerSize.width : 0
        } action: { place.now = $1 }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    @ViewBuilder private func content(_ p: TourPage) -> some View {
        switch p {
        case .hello: TourHello(film: film)
        case .search: TourSearch()
        case .leave: TourLeave(trip: trip)
        case .walk: TourWalk(film: film, trip: trip)
        case .ride: TourRide(film: film, drop: drop)
        case .arrived: TourArrived(film: film, trip: trip)
        case .places: TourPlaces()
        case .pace: TourPace(trip: trip)
        case .ticket: TourTicket()
        case .look: TourLook()
        case .location: TourWords { TourTitle(
                title: "Start from where you are.",
                note: "Your location shows the stops around you and starts journeys there. You can also type a start yourself."
            ) }
        }
    }

    // MARK: The head

    /// The way out, on every page but the last, which has none to skip; and over it, on board, the message as the iPhone shows it.
    private var head: some View {
        ZStack(alignment: .top) {
            if now != pages.last {
                Button { leave() } label: { Text("Skip").font(.body.weight(.medium)).padding(.horizontal, 6) }
                    .floating()
                    .tint(.primary)
                    .frame(maxWidth: .infinity, minHeight: 50, alignment: .trailing)
                    .padding(.trailing, 16)
                    .padding(.top, 4)
                    .offset(y: drop)
                    .transition(.opacity)
            }
            if isTold {
                TourMessage(trip: trip)
                    .onGeometryChange(for: Double.self) { $0.size.height } action: { messageHeight = $0 }
                    .transition(still ? .opacity : .offset(y: -190))
                    .accessibilitySortPriority(2)
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .animation(.easeOut(duration: 0.2), value: now == pages.last)
    }

    /// How far the message pushes down what stands at the top.
    private var drop: Double { isTold ? messageHeight + 8 : 0 }

    /// A moment into the ride the message comes down from the top, felt as the real one; with the next page it goes up again.
    private func tell() async {
        let goes = Animation.smooth(duration: 0.3)
        guard now == .ride else { return withAnimation(goes) { isTold = false } }
        #if DEBUG
            if Self.isDone { return isTold = true }
        #endif
        guard (try? await Task.sleep(for: .milliseconds(1300))) != nil else { return }
        withAnimation(still ? goes : .spring(duration: 0.6, bounce: 0.22)) { isTold = true }
        Haptics.play(.getOff)
        AccessibilityNotification.Announcement(TourMessage(trip: trip).spoken).post()
    }

    // MARK: The foot

    private var footer: some View {
        VStack(spacing: 16) {
            TourDots(count: pages.count, at: pages.firstIndex(of: now) ?? 0) { step($0) }
            Button(action: next) { Text(buttonTitle).font(.headline).multilineTextAlignment(.center).frame(
                maxWidth: .infinity,
                minHeight: 30
            ).contentTransition(.opacity) }
                .mainButton()
                .frame(maxWidth: 480)
                .accessibilityIdentifier("tour-next")
        }
        .padding(.horizontal, 24)
        .padding(.top, 4)
        .padding(.bottom, 10)
        .animation(.easeOut(duration: 0.25), value: now)
    }

    private var buttonTitle: LocalizedStringKey {
        switch now {
        case .hello: "Start"
        case .arrived: "Make it yours"
        case .location: "Continue"
        default: now == pages.last ? "Where to?" : "Continue"
        }
    }

    // MARK: On and back

    private func open() {
        pages = TourPlan.pages(
            asksLocation: location.authorization == .notDetermined,
            hasHome: search.saved.get(.home) != nil,
            hasWork: search.saved.get(.work) != nil
        )
        #if DEBUG
            if Self.plays || Self.firstPage.map({ !pages.contains($0) }) == true { pages = TourPage.allCases }
        #endif
        let first = Self.firstPage ?? .hello
        page = first
        place.now = Double(pages.firstIndex(of: first) ?? 0)
        let f = TourFilm(isCalm: still, isDark: scheme == .dark)
        film = f
        f.show(first)
        #if DEBUG
            if let t = Self.moment { f.hold(at: t) }
            if Self.plays { Task { await playThrough() } }
        #endif
        prepare(for: first)
        // (its first picture is there when it comes)
        Task {
            await TourStill.load(TourStill.name(still ? .round : .first, isDark: scheme == .dark))
            withAnimation(.easeOut(duration: 0.35)) { isIn = true }
        }
    }

    #if DEBUG
        /// Each page for as long as one looks at it.
        private func playThrough() async {
            if TourMeter.now?.isSearchOnly == true {
                for time in ["first", "second"] {
                    TourMeter.now?.begin("hello before it") { place.now }
                    try? await Task.sleep(for: .seconds(3))
                    TourMeter.now?.begin("search, " + time) { place.now }
                    step(1)
                    try? await Task.sleep(for: .seconds(4.5))
                    TourMeter.now?.end()
                    step(-1)
                }
                TourMeter.now?.finish()
                return
            }
            for p in pages {
                TourMeter.now?.begin(p.rawValue) { place.now }
                func wait(_ s: Double) async {
                    try? await Task.sleep(for: .seconds(s))
                }
                let settings = app.settings
                switch p {
                case .hello, .walk, .ride,
                     .arrived: await wait((TourReel.span(of: p).map { $0.upperBound - $0.lowerBound } ?? 0) + 1.2)
                case .search, .leave: await wait(4.2)
                case .pace:
                    await wait(1.6)
                    for kmh in [6.5, 3.0, 4.7] {
                        withAnimation(.snappy) { settings.settings.walkKmh = kmh }; await wait(1.1)
                    }
                case .look:
                    let was = settings.settings.appearance
                    await wait(1.4)
                    for look in [scheme == .dark ? "light" : "dark", scheme == .dark ? "dark" : "light", was] {
                        settings.settings.appearance = look; await wait(1.3)
                    }
                case .places, .ticket, .location: await wait(2.5)
                }
                p == pages.last ? leave(toSearch: true) : step(1)
            }
            TourMeter.now?.finish()
        }
    #endif

    private func next() {
        if now == .location,
           location
               .authorization ==
               .notDetermined { return location.start() } // (the system asks; its answer ends the tour)
        now == pages.last ? leave(toSearch: true) : step(1)
    }

    private func step(_ by: Int) {
        guard let i = pages.firstIndex(of: now), pages.indices.contains(i + by) else { return }
        withAnimation(still ? nil : .smooth(duration: 0.45)) { page = pages[i + by] }
    }

    private func turned(_ to: TourPage) {
        #if DEBUG
            let start = CACurrentMediaTime()
            defer { TourMeter.note("turned", since: start) }
        #endif
        film?.show(to)
        // (who has left the tour lying: a train there is still time for)
        if to == .search || to == .leave { trip = TourTrips.trip(after: AppClock.now) }
        if to == .arrived { Haptics.play(.arrived) }
        prepare(for: to)
        AccessibilityNotification.ScreenChanged().post()
    }

    /// The picture the page rests on, sharp and out of focus, before it is asked for.
    private func prepare(for p: TourPage) {
        let isDark = scheme == .dark
        Task {
            if p != .hello,
               TourReel.span(of: p) != nil || p == .look || p == .location
            { await TourStill.load(TourStill.name(
                TourReel.rest(of: p),
                isDark: isDark
            )) }
            if let next = pages.firstIndex(of: p).map({ $0 + 1 }), pages.indices.contains(next),
               let ground = TourReel.ground(of: pages[next])
            { await TourStill.load(
                TourStill.name(ground, isDark: isDark),
                .soft
            ) }
        }
    }

    /// The system's question has its answer, whichever.
    private func answered() {
        app.answeredLocation()
        if now == .location { leave(toSearch: true) }
        else { pages.removeAll { $0 == .location } } // (asked for under "Where do you live?": not once more)
    }

    /// Into the app, at once.
    private func leave(toSearch: Bool = false) {
        guard !isLeaving else { return }
        isLeaving = true
        app.searchesAfterTour = toSearch
        withAnimation(.easeIn(duration: 0.2)) { isIn = false } completion: { app.endTour() }
    }
}

extension EnvironmentValues {
    /// The page of the tour is the one on show.
    @Entry var isTourPageOn = false
    /// The page of the tour this stands on.
    @Entry var tourPage: TourPage?
}

/// How far the pages are swiped. (Read by the few views that go along with it, not by the pages.)
@Observable
final class TourPlace {
    /// In pages from the first.
    var now = 0.0
    /// How high the title and its note are on each page, and what the clock takes over them.
    var words: [TourPage: Double] = [:]
    var top = 0.0
}

/// How far one is: a dot for each page, the one on show longer. With VoiceOver it is swiped up and down.
private struct TourDots: View {
    let count: Int, at: Int
    let step: (Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0 ..< count, id: \.self) { i in
                Capsule().fill(.primary.opacity(i == at ? 0.9 : 0.36)).frame(width: i == at ? 20 : 6, height: 6)
            }
        }
        .animation(.snappy(duration: 0.3), value: at)
        // (a finger's height for VoiceOver, whose element is only as high as what is drawn. No `contentShape(.accessibility)`: the whole tour's element took that shape
        // too, and its button lay outside of it)
        .frame(minHeight: 44)
        .background(.primary.opacity(0.001))
        .padding(.vertical, -12)
        .accessibilityElement()
        .accessibilityLabel("Take a tour")
        .accessibilityValue("Page \(at + 1) of \(count)")
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
    }
}

/// The page's own colour over the sharp film: behind the title, over whatever passes under it, and behind the button and the dots. The words that the message pushes down take
/// it along, and further down there is more of it: they stand over the roofs there, no longer in the sky.
private struct TourVeil: View, Animatable {
    var drop: Double
    /// Where the words end, without the message.
    let words: Double
    let isDark: Bool
    var animatableData: Double { get { drop } set { drop = newValue } }

    var body: some View {
        GeometryReader { g in
            LinearGradient(
                stops: TourReel.veil(drop: drop, height: g.size.height, words: words, isDark: isDark).map { .init(
                    color: Palette.sheet.opacity($0.share),
                    location: $0.at
                ) },
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

/// What lies under the words: the film where one looks, and where one reads or chooses the same picture out of focus. It changes with the finger that swipes.
private struct TourGround: View {
    let place: TourPlace
    let pages: [TourPage]
    let film: TourFilm?
    /// How far the message has pushed the words down.
    let drop: Double
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var size

    /// 0…1: how much of the screen's width is a page with this behind it.
    private func share(_ s: TourPhoto?) -> Double {
        pages.enumerated()
            .reduce(0) { $0 + (TourReel.ground(of: $1.element) == s ? max(
                0,
                1 - abs(place.now - Double($1.offset))
            ) : 0) }
    }

    /// Where they end on the pages with the film; between two of them it goes along with the finger. Only letters larger than usual ask for more over the film.
    private func words(share: Double) -> Double {
        guard TourReel.asksForMore(size) else { return 0 }
        let all = pages.enumerated().reduce(0) { sum, p in
            sum +
                (TourReel
                    .ground(of: p.element) == nil ? max(0, 1 - abs(place.now - Double(p.offset))) *
                    (place.words[p.element] ?? 0) : 0)
        }
        return place.top + all / share
    }

    var body: some View {
        let sharp = share(nil), before = share(.walensee), after = share(.stmoritz)
        ZStack {
            Palette.sheet
            if let film { TourFilmView(film: film) }
            if sharp > 0 { TourVeil(drop: drop, words: words(share: sharp), isDark: scheme == .dark).opacity(sharp) }
            if before > 0 { blurred(.walensee).opacity(before) }
            if after > 0 { blurred(.stmoritz).opacity(after) }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func blurred(_ s: TourPhoto) -> some View {
        TourPicture(TourStill.name(s, isDark: scheme == .dark), .soft).background(Palette.sheet)
            .overlay(Palette.sheet.opacity(scheme == .dark ? 0.5 : 0.58))
    }
}
