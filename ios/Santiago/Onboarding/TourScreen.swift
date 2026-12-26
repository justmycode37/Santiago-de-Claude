import SwiftUI

/// The tour: a journey as a film (`TourFilm`), with the app's own words over it, in which one sets the app up on the way (docs/tour.md). The pages lie side by side
/// and are swiped or gone through with the button at their foot.
struct TourScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LocationService.self) private var location
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var pages: [TourPage] = []
    @State private var page: TourPage?
    @State private var film: TourFilm?
    @State private var place = TourPlace()
    /// The tab chosen on the page about Explore.
    @State private var tab = AppPage.map
    @State private var isIn = false
    @State private var isLeaving = false

    /// Where it opens (scenes for pictures).
    static var firstPage: TourPage?
    #if DEBUG
    /// The moment of what moves, and what has been done on the page.
    static var moment: Double?, isDone = false
    /// It goes on by itself, for a recording.
    static var plays = false
    #endif

    private var now: TourPage { page ?? .hello }

    var body: some View {
        ZStack {
            TourGround(place: place, pages: pages, film: film, isPhoto: tab == .explore)
            sideBySide
        }
        // (VoiceOver goes from the top down: how far one is and the way out come before the page)
        .overlay(alignment: .top) { head.accessibilityElement(children: .contain).accessibilitySortPriority(1) }
        .accessibilityElement(children: .contain)
        .opacity(isIn ? 1 : 0)
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .accessibilityAction(.escape) { leave() }
        .onAppear(perform: open)
        .onChange(of: page) { was, to in if was != nil, let to { turned(to) } }
        .onChange(of: location.authorization) { _, to in if to != .notDetermined, !isLeaving { answered() } }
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
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: p == .hello || p == .guide ? .bottom : .top)
                        .containerRelativeFrame(.horizontal)
                        .accessibilityHidden(p != now)
                        .id(p)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .scrollIndicators(.hidden)
        .onScrollGeometryChange(for: Double.self) { $0.containerSize.width > 0 ? $0.contentOffset.x / $0.containerSize.width : 0 } action: { place.now = $1 }
        .safeAreaInset(edge: .bottom, spacing: 0) { footer }
    }

    @ViewBuilder private func content(_ p: TourPage) -> some View {
        switch p {
        case .hello: TourHello(place: place)
        case .search: TourSearch(isOn: p == now)
        case .guide: TourGuide(film: film)
        case .explore: TourExplore(tab: tab)
        case .places: TourPlaces()
        case .travel: TourTravel()
        case .location: TourWords { TourTitle(title: "Start from where you are.", note: "Your location shows the stops around you and starts journeys there. You can also type a start yourself.") }.tourCredit()
        }
    }

    /// How far one is, and the way out: on every page but the last, which has none to skip.
    private var head: some View {
        HStack {
            TourDots(count: pages.count, at: pages.firstIndex(of: now) ?? 0, isOnPicture: isOnPicture) { step($0) }
            Spacer()
            if now != pages.last {
                Button { leave() } label: { Text("Skip").font(.body.weight(.medium)).padding(.horizontal, 6) }
                    .buttonStyle(.feltGlass)
                    .buttonBorderShape(.capsule)
                    .controlSize(.large)
                    .tint(.primary)
                    .transition(.opacity)
            }
        }
        .frame(minHeight: 50)
        .padding(.leading, 24).padding(.trailing, 16)
        .padding(.top, 4)
        .dynamicTypeSize(...DynamicTypeSize.accessibility1)
        .environment(\.colorScheme, isOnPhoto ? .dark : scheme)
        .animation(.easeOut(duration: 0.2), value: now)
    }
    @Environment(\.colorScheme) private var scheme
    private var isOnPhoto: Bool { now == .explore && tab == .explore }
    private var isOnPicture: Bool { switch now { case .hello, .guide, .explore, .location: true; case .search, .places, .travel: false } }

    private var footer: some View {
        VStack(spacing: 14) {
            if now == .explore {
                PageTabs(page: tab, isOnPhoto: tab == .explore) { to in withAnimation(still ? nil : .smooth(duration: 0.5)) { tab = to } }
                    .environment(\.colorScheme, isOnPhoto ? .dark : scheme)
                    .transition(.opacity)
            }
            Button(action: next) { Text(buttonTitle).font(.headline).multilineTextAlignment(.center).frame(maxWidth: .infinity, minHeight: 30) }
                .mainButton()
                .frame(maxWidth: 480)
                .accessibilityIdentifier("tour-next")
                .environment(\.colorScheme, isOnPhoto ? .dark : scheme)
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 10)
        .animation(.easeOut(duration: 0.25), value: now)
    }

    private var buttonTitle: LocalizedStringKey { now == .hello ? "Show me" : now == pages.last && now != .location ? "Where to?" : "Continue" }

    // MARK: On and back

    private func open() {
        pages = TourPlan.pages(asksLocation: location.authorization == .notDetermined, hasHome: search.saved.get(.home) != nil, hasWork: search.saved.get(.work) != nil)
        #if DEBUG
        if Self.plays || Self.firstPage.map({ !pages.contains($0) }) == true { pages = TourPage.allCases }
        if Self.isDone { tab = .explore }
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
        // (its first picture is there when it comes)
        Task {
            await TourStill.load(TourStill.first(isDark: scheme == .dark))
            withAnimation(.easeOut(duration: 0.35)) { isIn = true }
        }
    }

    #if DEBUG
    /// Each page for as long as one looks at it, with the slide along the tabs.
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
            func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            switch p {
            case .hello: await wait(TourShot.landwasser.seconds + 1.5)
            case .search: await wait(4.5)
            case .guide: await wait(TourReel.end + 1.5)
            case .explore:
                await wait(2)
                for to in [AppPage.map, .explore] { withAnimation(.smooth(duration: 0.5)) { tab = to }; await wait(0.5) }
                await wait(3)
            case .places, .travel, .location: await wait(2.5)
            }
            p == pages.last ? leave(toSearch: true) : step(1)
        }
        TourMeter.now?.finish()
    }
    #endif

    private func next() {
        if now == .location { return location.start() } // (the system asks; its answer ends the tour)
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
        // (what the next page rests on)
        let isDark = scheme == .dark
        if let soon = to == .guide ? TourStill.name(.stmoritz, isDark: isDark) : to == .explore ? TourStill.platform(isDark: isDark) : nil { Task { await TourStill.load(soon) } }
        AccessibilityNotification.ScreenChanged().post()
    }

    /// The system's question has its answer, whichever.
    private func answered() {
        app.answeredLocation()
        if now == .location { leave(toSearch: true) }
    }

    /// Into the app, at once.
    private func leave(toSearch: Bool = false) {
        guard !isLeaving else { return }
        isLeaving = true
        app.searchesAfterTour = toSearch
        withAnimation(.easeIn(duration: 0.2)) { isIn = false } completion: { app.endTour() }
    }
}

/// How far the pages are swiped, and where the first one's words are. (Read by the few views that go along with it, not by the pages.)
@Observable
final class TourPlace {
    /// In pages from the first.
    var now = 0.0
    /// Where the first page's words begin, from the top of the screen.
    var top = 540.0
}

/// How far one is: a dot for each page, the one on show longer. With VoiceOver it is swiped up and down.
private struct TourDots: View {
    let count: Int, at: Int
    /// A picture lies under them, which may be as light or as dark as they are.
    let isOnPicture: Bool
    let step: (Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule().fill(.primary.opacity(i == at ? 0.85 : isOnPicture ? 0.42 : 0.22)).frame(width: i == at ? 18 : 6, height: 6)
            }
        }
        .animation(.snappy(duration: 0.25), value: at)
        // (a finger's height for VoiceOver, whose element is only as high as what is drawn. No `contentShape(.accessibility)`: the whole tour's element took that shape
        // too, and its button lay outside of it)
        .frame(minHeight: 44)
        .background(.primary.opacity(0.001))
        .accessibilityElement()
        .accessibilityLabel("Take a tour")
        .accessibilityValue("Page \(at + 1) of \(count)")
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
    }
}

/// What lies under the words: the film where one looks, the page's colour where one reads, a photo where the app suggests something. It changes with the finger that
/// swipes.
private struct TourGround: View {
    let place: TourPlace
    let pages: [TourPage]
    let film: TourFilm?
    let isPhoto: Bool
    @Environment(\.dynamicTypeSize) private var textSize

    private enum Kind { case hello, film, still, paper, explore }
    private func kind(_ p: TourPage) -> Kind {
        switch p {
        case .hello: .hello
        case .guide: .film
        case .location: .still
        case .search, .places, .travel: .paper
        case .explore: .explore
        }
    }

    /// 0…1: how much of the screen's width is a page of this kind.
    private func share(_ k: Kind) -> Double { pages.enumerated().reduce(0) { $0 + (kind($1.element) == k ? max(0, 1 - abs(place.now - Double($1.offset))) : 0) } }

    var body: some View {
        let paper = share(.paper), hello = share(.hello), guide = share(.film), explore = share(.explore), still = share(.still) + (isPhoto ? 0 : explore)
        ZStack {
            if let film { TourFilmView(film: film) }
            if hello > 0 {
                GeometryReader { g in
                    let words = place.top / max(g.size.height, 1)
                    LinearGradient(stops: [.init(color: .clear, location: max(0, words - 0.09)), .init(color: Palette.sheet.opacity(0.8), location: words - 0.01),
                                           .init(color: Palette.sheet.opacity(0.96), location: min(1, words + 0.04)), .init(color: Palette.sheet, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .opacity(hello)
            }
            // (the title over whatever passes under it, forest and rock)
            if guide > 0 {
                LinearGradient(stops: [.init(color: Palette.sheet.opacity(0.62), location: 0), .init(color: Palette.sheet.opacity(0.5), location: 0.14), .init(color: Palette.sheet.opacity(0.18), location: 0.22), .init(color: .clear, location: 0.3)], startPoint: .top, endPoint: .bottom)
                    .opacity(guide)
            }
            // (a page with words over a picture: its sky goes over into the page's colour)
            if still > 0 {
                // (very large words reach down to the button)
                let reach = textSize.isAccessibilitySize ? 1.0 : 0.5
                LinearGradient(stops: [.init(color: Palette.sheet.opacity(0.9), location: 0), .init(color: Palette.sheet.opacity(reach == 1 ? 0.88 : 0.75), location: reach - 0.2), .init(color: .clear, location: reach)], startPoint: .top, endPoint: .bottom)
                    .opacity(still)
            }
            if explore > 0, isPhoto { photo.opacity(explore).transition(.opacity) }
            if paper > 0 { Rectangle().fill(.thinMaterial).overlay(Palette.sheet.opacity(0.88)).opacity(paper) }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The castle in the upper part, across the whole width; where the words are the water goes over into the dark.
    private var photo: some View {
        Self.water.overlay(alignment: .top) {
            TourPicture("explore").aspectRatio(1206.0 / 1822, contentMode: .fit)
                .overlay { LinearGradient(stops: [.init(color: .black.opacity(0.35), location: 0), .init(color: .clear, location: 0.2), .init(color: .clear, location: 0.6), .init(color: Self.water, location: 1)], startPoint: .top, endPoint: .bottom) }
        }
    }
    private static let water = Color(red: 0.13, green: 0.12, blue: 0.16)
}
