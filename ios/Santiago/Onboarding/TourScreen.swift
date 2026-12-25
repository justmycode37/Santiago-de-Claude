import SwiftUI

/// The tour: a short film of the app itself, over its own map (`TourStage`), in which one sets it up on the way (docs/tour.md). A clear full-screen cover; the
/// pages lie side by side and are swiped or gone through with the button at their foot.
struct TourScreen: View {
    @Environment(AppModel.self) private var app
    @Environment(SearchStore.self) private var search
    @Environment(LocationService.self) private var location
    @Environment(LiveVehiclesStore.self) private var live
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var pages: [TourPage] = []
    @State private var page: TourPage?
    @State private var stage: TourStage?
    @State private var place = TourPlace()
    /// The tab chosen on the page about Explore.
    @State private var tab = AppPage.map
    @State private var isIn = false
    @State private var isLeaving = false
    @State private var foot = 0.0
    @State private var height = 0.0

    /// Where it opens (scenes for pictures).
    static var firstPage: TourPage?
    #if DEBUG
    /// The moment of what moves, and what has been done on the page.
    static var moment: Double?, isDone = false
    /// Only what lies under the words (it is seen by nobody but the camera).
    static var isBare = false
    /// It goes on by itself, for a recording.
    static var plays = false
    private var isBare: Bool { Self.isBare }
    #else
    private let isBare = false
    #endif

    private var now: TourPage { page ?? .hello }

    var body: some View {
        ZStack {
            TourGround(place: place, pages: pages, still: stage?.still, isPhoto: tab == .explore, foot: foot, isBare: isBare)
            sideBySide.opacity(isBare ? 0 : 1)
        }
        .overlay(alignment: .top) { if !isBare { head } }
        .statusBarHidden(isBare)
        .persistentSystemOverlays(isBare ? .hidden : .automatic)
        .onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom } action: { height = $0; makeRoom() }
        .onChange(of: foot) { _, _ in makeRoom() }
        .onChange(of: place.top) { _, _ in makeRoom() }
        .onChange(of: place.card) { _, _ in makeRoom() }
        .onChange(of: place.titles) { _, _ in makeRoom() }
        .opacity(isIn ? 1 : 0)
        .presentationBackground(.clear)
        .interactiveDismissDisabled()
        .accessibilityAction(.escape) { leave() }
        .onAppear(perform: open)
        .onChange(of: page) { was, to in if was != nil, let to { turned(to) } }
        .onChange(of: location.authorization) { _, to in if to != .notDetermined, !isLeaving { answered() } }
        .onDisappear {
            stage?.strike(showsUser: location.isAuthorized)
            stage = nil
            TourStill.forget()
        }
    }

    // MARK: The pages

    private var sideBySide: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(pages) { p in
                    content(p)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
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
        .safeAreaInset(edge: .bottom, spacing: 0) { footer.onGeometryChange(for: CGFloat.self) { $0.size.height + $0.safeAreaInsets.bottom } action: { foot = $0 } }
    }

    @ViewBuilder private func content(_ p: TourPage) -> some View {
        switch p {
        case .hello: TourHello(place: place)
        case .search: TourSearch(isOn: p == now)
        case .guide: TourGuide(stage: stage, place: place)
        case .explore: TourExplore(tab: tab, place: place)
        case .places: TourPlaces()
        case .travel: TourTravel()
        case .location: TourTitle(title: "Start from where you are.", note: "Your location shows the stops around you and starts journeys there. You can also type a start yourself.",
                                     over: (place, .location))
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    /// How far one is, and the way out: on every page but the last, which has none to skip.
    private var head: some View {
        HStack {
            TourDots(count: pages.count, at: pages.firstIndex(of: now) ?? 0) { step($0) }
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
        let s = TourStage(map: app.map, live: live, isCalm: still)
        stage = s
        makeRoom()
        s.show(first)
        #if DEBUG
        if let t = Self.moment { s.hold(at: t) }
        if Self.plays { Task { await playThrough() } }
        #endif
        withAnimation(.easeOut(duration: 0.35)) { isIn = true }
        Task { for t in TourStill.allCases { _ = await TourStill.load(t.rawValue + (scheme == .dark ? "-dark" : "-light")) } }
    }

    #if DEBUG
    /// Each page for as long as one looks at it, with the slide along the tabs.
    private func playThrough() async {
        for p in pages {
            func wait(_ s: Double) async { try? await Task.sleep(for: .seconds(s)) }
            switch p {
            case .hello: await wait(9)
            case .search: await wait(4.5)
            case .guide: await wait(DemoTimeline.end + 1.5)
            case .explore:
                await wait(2)
                for to in [AppPage.map, .explore] { withAnimation(.smooth(duration: 0.5)) { tab = to }; await wait(0.5) }
                await wait(3)
            case .places, .travel, .location: await wait(2.5)
            }
            p == pages.last ? leave(toSearch: true) : step(1)
        }
    }
    #endif

    /// The parts of the map that are covered: its middle lies in what is left, and so does the line that says whose it is.
    private func makeRoom() {
        guard height > 0 else { return }
        let edge = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first?.safeAreaInsets ?? .zero
        stage?.room = switch now {
        case .hello: UIEdgeInsets(top: edge.top, left: 0, bottom: min(max(foot, height - place.top + 30), height * 0.62), right: 0)
        case .search, .guide: UIEdgeInsets(top: min(place.titles[.guide] ?? 170, height * 0.3), left: 0, bottom: min(place.card + foot + 16, height * 0.6), right: 0)
        default: UIEdgeInsets(top: min(place.titles[now] ?? 230, height * 0.4), left: 0, bottom: foot, right: 0)
        }
    }

    private func next() {
        if now == .location { return location.start() } // (the system asks; its answer ends the tour)
        now == pages.last ? leave(toSearch: true) : step(1)
    }

    private func step(_ by: Int) {
        guard let i = pages.firstIndex(of: now), pages.indices.contains(i + by) else { return }
        withAnimation(still ? nil : .smooth(duration: 0.45)) { page = pages[i + by] }
    }

    private func turned(_ to: TourPage) {
        makeRoom()
        stage?.show(to)
        AccessibilityNotification.ScreenChanged().post()
    }

    /// The system's question has its answer, whichever.
    private func answered() {
        app.answeredLocation()
        if now == .location { leave(toSearch: true) }
    }

    /// Into the app, at once: its words go, and the map under them is the app's again.
    private func leave(toSearch: Bool = false) {
        guard !isLeaving else { return }
        isLeaving = true
        app.searchesAfterTour = toSearch
        withAnimation(.easeIn(duration: 0.2)) { isIn = false } completion: { app.endTour() }
    }
}

/// How far the pages are swiped, and how much of the map they cover. (Read by the few views that go along with it, not by the pages.)
@Observable
final class TourPlace {
    /// In pages from the first.
    var now = 0.0
    /// Where the first page's words begin, from the top of the screen, and how high the guide is on its glass.
    var top = 540.0
    /// Where the title of a page over the map ends.
    var titles: [TourPage: Double] = [:]
    var card = 200.0
}

/// How far one is: a dot for each page, the one on show longer. With VoiceOver it is swiped up and down.
private struct TourDots: View {
    let count: Int, at: Int
    let step: (Int) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Capsule().fill(.primary.opacity(i == at ? 0.85 : 0.22)).frame(width: i == at ? 18 : 6, height: 6)
            }
        }
        .animation(.snappy(duration: 0.25), value: at)
        .accessibilityElement()
        .accessibilityLabel("Take a tour")
        .accessibilityValue("Page \(at + 1) of \(count)")
        .accessibilityAdjustableAction { step($0 == .increment ? 1 : -1) }
    }
}

/// What lies between the map and the words: nothing where the map is looked at but the soft edges of the screen, the page's colour where one reads, a photo
/// where the app suggests something. It changes with the finger that swipes.
private struct TourGround: View {
    let place: TourPlace
    let pages: [TourPage]
    let still: TourStill?
    let isPhoto: Bool
    let foot: Double
    let isBare: Bool
    @Environment(\.colorScheme) private var scheme

    private enum Kind { case hello, map, paper, explore }
    private func kind(_ p: TourPage) -> Kind {
        switch p {
        case .hello: .hello
        case .guide, .location: .map
        case .search, .places, .travel: .paper
        case .explore: .explore
        }
    }

    /// 0…1: how much of the screen's width is a page of this kind.
    private func share(_ k: Kind) -> Double { pages.enumerated().reduce(0) { $0 + (kind($1.element) == k ? max(0, 1 - abs(place.now - Double($1.offset))) : 0) } }

    /// How far down the titles over the map reach, going over from page to page with the finger.
    private var titled: Double {
        let on = pages.enumerated().compactMap { i, p in kind(p) == .map || kind(p) == .explore ? (place.titles[p] ?? 200, max(0, 1 - abs(place.now - Double(i)))) : nil }
        let all = on.reduce(0) { $0 + $1.1 }
        return all > 0 ? on.reduce(0) { $0 + $1.0 * $1.1 } / all : 200
    }

    var body: some View {
        let paper = share(.paper), hello = share(.hello), explore = share(.explore), map = share(.map) + (isPhoto ? 0 : explore)
        ZStack {
            Color.clear.overlay { if let still { TourPicture(still.rawValue + (scheme == .dark ? "-dark" : "-light")).id(still).transition(.opacity) } }
                .animation(.easeInOut(duration: 0.35), value: still)
            if hello > 0, !isBare {
                GeometryReader { g in
                    let words = place.top / max(g.size.height, 1)
                    LinearGradient(stops: [.init(color: .clear, location: max(0, words - 0.09)), .init(color: Palette.sheet.opacity(0.8), location: words - 0.01),
                                           .init(color: Palette.sheet.opacity(0.96), location: min(1, words + 0.04)), .init(color: Palette.sheet, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .opacity(hello)
                // (the clock and the dots can be read)
                VStack { EdgeBlur(edge: .top, span: .init(end: 150, full: 40)); Spacer(minLength: 0) }.opacity(hello)
            }
            if map > 0, !isBare {
                VStack(spacing: 0) {
                    EdgeBlur(edge: .top, span: .init(end: titled + 90, full: titled - 30))
                    Spacer(minLength: 0)
                    EdgeBlur(edge: .bottom, span: .init(end: foot + 40, full: foot * 0.6))
                }
                .opacity(map)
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
