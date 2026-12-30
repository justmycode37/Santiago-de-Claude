import CoreLocation
import Observation
import SwiftUI

/// What the Now page shows above the departures: for Home, Work and the usual routes, when to leave for them from here. It asks the
/// engine for one plan a card, only while the page is on show, and again when the answer is a minute or two old, when none of its
/// connections can be reached any more, when you are somewhere else, or when it is asked to. In between the minutes go on by themselves.
@Observable
final class NowStore {
    struct Card: Identifiable {
        var target: NowTarget
        /// The ways there, as the last answer had them.
        var options: [NowOption] = []
        /// When that was, Unix seconds; nil before the first answer.
        var asked: Double?
        /// Where from.
        var from: LatLon?
        /// The last tries that had no answer.
        var retry = NowRetry()
        var id: String { target.id }
    }

    private(set) var cards: [Card] = []
    /// Where you are as the cards take it; nil while nobody knows well enough (`LocationService.goodFix`). It follows in steps: the page is
    /// not drawn again at every fix.
    private(set) var here: LatLon?
    /// "Precise Location" is off for the app: kilometres off, "here" says nothing about when to leave.
    var isRough: Bool { app.location.isAuthorized && !app.location.isPrecise }

    /// What is known of it else.
    let finder: HereFinder
    /// The saved journeys' cards.
    let journeys: SavedCardStore

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let search: SearchStore
    @ObservationIgnored private let engine: JourneyEngine
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let online: () -> Bool
    /// (nobody outside hears of what a test keeps)
    @ObservationIgnored private let tell: (NowKept) -> Void
    /// (not the app's clock, which can jump)
    @ObservationIgnored private let secs: () -> Double
    /// The last answers, also of the last time the app was open: what is shown without a connection. Only while the searches are remembered (`keeps`).
    @ObservationIgnored private var kept: NowKept
    @ObservationIgnored private var pins: NowPins
    @ObservationIgnored private var deletions = NowKept.deletions
    @ObservationIgnored private var tried: [String: Double] = [:]
    @ObservationIgnored private var turn = 0
    /// The settings the answers were asked with.
    @ObservationIgnored private var askedWith: Kante_V1_PlanOptions?
    @ObservationIgnored private var askedBy = Kante_V1_Choose()

    init(
        app: AppModel,
        search: SearchStore,
        engine: JourneyEngine? = nil,
        defaults: UserDefaults = .standard,
        savedJourneys: SavedJourneyStore? = nil,
        finder: HereFinder? = nil,
        now: @escaping () -> Date = { AppClock.now },
        secs: @escaping () -> Double = NowRetry.clock,
        online: (() -> Bool)? = nil,
        tell: ((NowKept) -> Void)? = nil
    ) {
        (self.app, self.search, self.defaults, self.now) = (app, search, defaults, now)
        self.tell = tell ?? { if defaults == .standard { OutsideStore.shared.tell($0) } }
        self.secs = secs
        self.finder = finder ?? HereFinder()
        let engine = engine ?? JourneyEngine(app.kante)
        self.engine = engine
        journeys = SavedCardStore(
            list: { [weak app] t in (savedJourneys ?? app?.journeys.saved)?.list(now: t) ?? [] },
            keep: { [weak app] old, new in (savedJourneys ?? app?.journeys.saved)?.update(old, with: new) },
            engine: engine,
            options: { [weak app] in app?.settings.settings.planOptions ?? .init() },
            defaults: defaults,
            now: now,
            secs: secs
        )
        self.online = online ?? { [weak app] in app?.journeys.isOnline ?? true }
        // (an app of before may have kept some all the same)
        if !app.settings.settings.searchHistory { defaults.removeObject(forKey: NowKept.key) }
        (kept, pins) = (.read(defaults), .read(defaults))
        NowKept
            .dropGone(defaults, now: min(now(), Date()).timeIntervalSince1970) // (at a simulated later day none goes)
    }

    /// The answers tell where they go and are: with "Remember searches" off none of them is kept.
    private var keeps: Bool { app.settings.settings.searchHistory }
    private func write(_ t: Double) {
        if keeps { kept.write(defaults, now: t) }
        tellOutside()
    }
    /// The widget "Saved places" says when to leave as the cards had it last: for Home and Work where they are now.
    func tellOutside() {
        var now = kept
        now.answers = now.answers
            .filter { id, a in
                SavedRole(rawValue: id).flatMap { search.saved.get($0) }.map { a.to.isSame(.init($0.p)) } ?? false
            }
        tell(now)
    }

    var isOnline: Bool { online() }
    /// Neither, or which of the two is still to be set.
    var missing: [SavedRole] { [.home, .work].filter { search.saved.get($0) == nil } }

    /// The cards with what is kept of the last time, for the app's first picture.
    func showKept() {
        #if DEBUG
            if isStandIn { return }
        #endif
        update(inOrder: true)
    }

    /// The page is on show: until the task ends the cards follow what is saved, where you are and the time.
    func run() async {
        #if DEBUG
            if isStandIn { return }
        #endif
        var isBack = true // (looked at anew: the cards are still there, only their order may be another one)
        while !Task.isCancelled {
            update(inOrder: isBack)
            isBack = false
            await refreshAll()
            let rest = app.location.isAuthorized ? HereLook.pauseS(finder.place) : HereLook.restS
            await app.location.rest(here != nil && isOnline ? NowRetry.pause(
                cards.map(\.retry) + journeys.waiting,
                at: secs(),
                most: rest
            ) : rest)
        }
    }

    private func look() {
        finder.update(app.location)
        let found = app.location.goodFix.map { LatLon($0.coordinate) }
        if let a = found, let b = here, a.metres(to: b) < 10 { return }
        if found != here { here = found }
    }

    /// What the card says now.
    func shown(_ c: Card, now: Double) -> NowShown {
        .of(
            c.options,
            asked: c.asked,
            from: c.from,
            failed: c.retry.isSaid(),
            here: here,
            place: finder.place,
            isPrecise: !isRough,
            isOnline: isOnline,
            now: now
        )
    }

    /// When a connection can be reached no more, after `now`: another one takes its place.
    func goes(after now: Date) -> [Date] {
        cards.flatMap(\.options).filter { !$0.isWalk }.map { Date(timeIntervalSince1970: $0.leave + NowOption.grace) }
            .filter { $0 > now } + journeys.goes(after: now)
    }

    /// Which cards there are; what is known of one stays. `inOrder`: the likeliest first, else each keeps its place.
    func update(inOrder: Bool = false) {
        #if DEBUG
            if isStandIn { return }
        #endif
        // (the history was cleared, and the last answers with it)
        if deletions != NowKept.deletions {
            (deletions, kept, cards) = (NowKept.deletions, NowKept(), [])
            tried.removeAll()
            underWay.removeAll()
            owed.removeAll()
        }
        // (where Home was does not stay here once it is taken away in the settings)
        for role in [SavedRole.home, .work] where kept.answers[role.rawValue] != nil && search.saved.get(role) == nil {
            kept.answers[role.rawValue] = nil
            write(now().timeIntervalSince1970)
        }
        look()
        let t = now(), ms = t.timeIntervalSince1970 * 1000
        let useHistory = keeps && search.history.isOn()
        let wanted = NowTargets
            .targets(pins: pins.list, saved: search.saved.list, journeys: journeys.ends(now: t.timeIntervalSince1970),
                     history: useHistory ? search.history.log.list : [],
                     here: here, hour: Self.hour(t), now: ms)
            {
                Self.hour(Date(timeIntervalSince1970: $0 / 1000))
            }
        let targets = inOrder ? wanted : NowTargets.keepingOrder(cards.map(\.target), wanted)
        if targets == cards.map(\.target) { return }
        cards = targets.map { target in
            let to = NowKept.End(target.to)
            if var old = cards.first(where: { $0.id == target.id }) {
                if to.isSame(.init(old.target.to)) { old.target = target; return old }
                // (Home or Work is somewhere else now: what is still being asked is the way to the old place)
                (tried[target.id], underWay[target.id]) = (nil, nil)
            }
            guard let k = kept.answers[target.id], k.to.isSame(to) else { return Card(target: target) }
            return Card(target: target, options: k.options, asked: k.asked, from: k.from)
        }
    }

    private static func hour(_ t: Date) -> Int {
        SwissTime.calendar.component(.hour, from: t)
    }

    /// The places' cards and the saved journeys', side by side.
    func refreshAll(_ all: Bool = false) async {
        async let saved: Void = journeys.refresh(all: all, online: isOnline)
        await refresh(all: all)
        await saved
    }

    /// The engine on this device has opened: what had no answer without it is asked for now.
    /// - Parameter times: how often it has since the start; each time counts once
    func engineOpened(_ times: Int) async {
        guard times > opened else { return }
        opened = times
        // (what still waits for it is answered by itself)
        let waiting = Set(underWay.keys)
        for i in cards.indices
            where !waiting.contains(cards[i].id) && (cards[i].retry.isFailing || cards[i].asked == nil)
        {
            (cards[i].retry, tried[cards[i].id]) = (NowRetry(), nil)
            // (also with an answer of just before, which is no reason to wait)
            owed.insert(cards[i].id)
        }
        let savedWaiting = journeys.engineOpened()
        async let saved: Void = journeys.refresh(but: savedWaiting, online: isOnline)
        await refresh(but: waiting)
        await saved
    }
    @ObservationIgnored private var opened = 0
    /// The cards that had no answer without the engine, until they are asked for again.
    @ObservationIgnored private var owed: Set<String> = []
    /// The cards that are being asked for, with their turn.
    @ObservationIgnored private var underWay: [String: Int] = [:]

    /// Asks for the cards that need it, side by side; `all`: for every one (pulled down); `but`: not for these.
    func refresh(all: Bool = false, but others: Set<String> = []) async {
        #if DEBUG
            if isStandIn { return }
        #endif
        look()
        guard let from = here else { return }
        let online = isOnline
        let options = app.settings.settings.planOptions, preferences = app.settings.settings.routePreferences,
            t = now().timeIntervalSince1970
        let isOther = askedWith.map { $0 != options || askedBy != preferences } ?? false
        var due: [Card] = [], tickets: [String: UInt32] = [:]
        let at = secs()
        for i in cards.indices {
            let c = cards[i]
            if others.contains(c.id) { continue }
            let regular = NowOption.isDue(
                c.options, asked: c.asked, tried: tried[c.id],
                moved: c.from.map { from.metres(to: $0) }, now: t
            )
            var slot = c.retry
            guard let ticket = slot.begin(at: at, due: regular, force: all || isOther || owed.contains(c.id),
                                          online: online)
            else { continue }
            tickets[c.id] = ticket
            cards[i].retry = slot
            due.append(c)
        }
        guard !due.isEmpty else { return }
        self.turn += 1
        // (what is asked for before the history is cleared is not kept, whenever its answer comes: `update` may have taken note of that by then)
        let turn = self.turn, deletions = deletions
        var open = Set(due.map(\.id))
        let wasOwed = owed.intersection(open)
        owed.subtract(open)
        for id in open { underWay[id] = turn }
        defer { for c in due where underWay[c.id] == turn { underWay[c.id] = nil } }
        let avoids = options.stairs != .ok
        await withTaskGroup(of: NowAnswer<[NowOption]>.self) { group in
            for c in due {
                tried[c.id] = t
                let end = JourneyEnd(c.target.to.searchResult.appPlace)
                let trip = JourneyTrip(
                    from: JourneyEnd(.currentLocation(from.coordinate)),
                    to: end,
                    query: JourneyTimeQuery(),
                    options: options,
                    lessOutside: preferences.lessOutside,
                    preferences: preferences
                )
                let id = c.id
                group.addTask { [engine] in
                    do {
                        let r = try await trip.plan(engine).result
                        return NowAnswer(
                            id: id,
                            result: .success(((r?.list ?? []) + (r?.walk.map { [$0] } ?? []))
                                .compactMap { NowOption(JourneyTimeline(
                                    $0,
                                    destination: ""
                                ), avoidsStairs: avoids) })
                        )
                    } catch { return NowAnswer(id: id, result: .failure(error)) }
                }
            }
            for await a in group {
                let id = a.id
                guard !Task.isCancelled, deletions == NowKept.deletions else { continue }
                open.remove(id)
                guard underWay[id] == turn, let ticket = tickets[id],
                      let i = cards.firstIndex(where: { $0.id == id }) else { continue }
                underWay[id] = nil
                switch a.result {
                case .success(let found):
                    guard let result = cards[i].retry.finish(ticket, at: secs(), allowStore: keeps),
                          result.replace else { continue }
                    (cards[i].options, cards[i].asked, cards[i].from) = (found, t, from)
                    if result.store { kept.answers[id] = .init(
                        options: found,
                        asked: t,
                        from: from,
                        to: .init(cards[i].target.to)
                    ) }
                case .failure(let error):
                    cards[i].retry.finish(ticket, at: secs(), error: error)
                    if error is CancellationError { tried[id] = nil }
                }
            }
        }
        // (cancelled, the page was left: asked for at once when it is back)
        for id in open where underWay[id] == turn {
            if let ticket = tickets[id], let i = cards.firstIndex(where: { $0.id == id }) {
                cards[i].retry.finish(ticket, at: secs(), cancelled: true)
            }
            tried[id] = nil
            if wasOwed.contains(id) { owed.insert(id) }
        }
        if open.isEmpty, turn == self.turn { (askedWith, askedBy) = (options, preferences) }
        if !due.isEmpty, !Task.isCancelled, deletions == NowKept.deletions { write(t) }
    }

    /// Removed by hand: nothing of it stays here either.
    /// - Returns: its pin, for `cameBack`
    @discardableResult
    func forget(_ id: String) -> NowPins.Gone {
        let gone = cards.first { $0.id == id }.map { pins.remove($0.target) } ?? []
        if !gone.isEmpty { pins.write(defaults) }
        (kept.answers[id], tried[id], underWay[id]) = (nil, nil, nil)
        cards.removeAll { $0.id == id }
        write(now().timeIntervalSince1970)
        return gone
    }

    /// On top of all others, until it is unpinned.
    func pin(_ t: NowTarget) {
        pins.add(t)
        pins.write(defaults)
        update()
    }

    /// Back among the others, where it belongs now.
    /// - Returns: its pin where it has no card without it (nothing but the pin kept it, or there are four others): for `cameBack`
    func unpin(_ t: NowTarget) -> NowPins.Gone? {
        let gone = pins.remove(t)
        pins.write(defaults)
        update(inOrder: true)
        return cards.contains { NowTargets.isSame($0.target.to, t.to) } ? nil : gone
    }

    /// "Undo": its card is there at once, where it was, not with the next turn of `run`, and asked for again.
    func cameBack(_ gone: NowPins.Gone = []) {
        if !gone.isEmpty {
            pins.restore(gone)
            pins.write(defaults)
        }
        update(inOrder: true)
        Task { await refresh() }
    }

    #if DEBUG
        /// Cards that are not asked for (scenes, previews).
        func show(_ cards: [Card], here: LatLon?) {
            (self.cards, self.here, isStandIn) = (cards, here, true)
        }
        @ObservationIgnored private var isStandIn = false
    #endif
}
