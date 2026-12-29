import Foundation
import Observation
import WatchKit
import WidgetKit

/// The trip on the watch: the one the iPhone follows, or one that was started here. What it says and when is decided in `WatchTrips`; here it is asked for, kept,
/// booked and shown.
@Observable final class TripStore {
    /// What it says now; nil: no trip is followed. Its times are by the watch's clock.
    private(set) var now: TripNow?
    private(set) var words: TripNowWords?
    /// Its rides and times, for the steps. (By the timetable's clock.)
    private(set) var journey: OutsideJourney?
    /// It was started here; else the iPhone follows it.
    private(set) var isOwn = false
    /// The watch would tell when to get off, and watchOS may not show it.
    private(set) var isSilent = false
    /// Nothing new has come for a while.
    private(set) var isStale = false
    /// When this was looked at, by the watch's clock: for `\.shownAt`. "24 min" becomes "4:12" and the traveller moves on along the line with it, also where `now` stays the same.
    private(set) var at = Date.now

    /// Its name for watchOS, which wakes the app for it.
    static let refreshID = "trip"
    @ObservationIgnored let notices = TripNotices()
    /// The trip's page is the one on show.
    @ObservationIgnored var isOnPage: () -> Bool = { false }

    @ObservationIgnored private let store: OutsideStore
    @ObservationIgnored private let phone: PhoneLink
    @ObservationIgnored private var trips: WatchTrips
    @ObservationIgnored private var kept: WatchTrips
    @ObservationIgnored private var texts = WatchTexts()
    @ObservationIgnored private var engine = OwnServer.address
    /// The next of the saved journeys, for the complications.
    @ObservationIgnored private var saved: [OutsideJourney] = []
    @ObservationIgnored private var asked = WatchTrips.Asked()
    @ObservationIgnored private var isAsking = false
    @ObservationIgnored private var askRound = 0
    @ObservationIgnored private var askTask: Task<Void, Never>?
    @ObservationIgnored private var askedPhone = 0.0
    /// Up to here what has come was seen to; nil: not on screen.
    @ObservationIgnored private var felt: Double?
    /// Since when the iPhone has been out of reach with the app in front (`PhoneClock.steady`); nil: it is not.
    @ObservationIgnored private var aloneFrom: Double?
    @ObservationIgnored private var clock: Task<Void, Never>?

    init(store: OutsideStore, phone: PhoneLink) {
        (self.store, self.phone, trips) = (store, phone, store.watchTrips)
        kept = trips
        notices.isFelt = { [weak self] in self?.isFelt ?? false }
        notices.attach()
    }

    /// The timetable's time.
    private var time: Double { Date.now.timeIntervalSince1970 + store.clockError }
    private var isFelt: Bool { WatchTrips.isFelt(sight, isOnPage: isOnPage(), isDenied: notices.isDenied) }

    // MARK: From outside

    /// What is kept can be read now: the watch may have been locked since a restart when this was made. (Nothing is followed until then.)
    func open() {
        guard trips == WatchTrips() else { return }
        trips = store.watchTrips
        kept = trips
    }

    /// A letter of the iPhone's, or what of it was kept.
    func take(_ news: WatchNews) {
        let t = time, before = trips.followed(now: t)
        putRight(t)
        texts = WatchTexts(words: news.state.words, watch: news.words, isRightToLeft: news.state.isRightToLeft)
        engine = news.state.engine
        saved = news.journeys.filter { !$0.isFollowed }
        if trips.hear(news, now: t) { tellEnd() }
        let after = trips.followed(now: t)
        if let before, after.map({ !WatchTripRules.isSame(before, $0) }) ?? true {
            cancelAsk()
            if after != nil { asked = WatchTrips.Asked(isHasty: true) }
        }
        look()
    }

    /// How the app is seen.
    @ObservationIgnored var sight = WatchTrips.Sight.away {
        didSet {
            guard sight != oldValue else { return }
            // (one that was still open when the app was put to sleep gets no answer any more)
            if oldValue == .away { cancelAsk() }
            felt = sight == .front ? time : nil
            if sight == .front {
                asked.isHasty = true
                // (a complication may have asked meanwhile)
                hearComplications()
                settle(asks: false)
            }
            look()
            if sight == .away { refreshLater() }
        }
    }

    /// Follow this one from the watch.
    func start(_ journey: OutsideJourney) {
        if trips.start(journey, isPhoneNear: phone.isNear, now: time) { tellEnd() }
        cancelAsk()
        asked = WatchTrips.Asked(isHasty: true)
        look()
        if trips.own != nil { settle(asks: true) }
    }
    /// What is booked is what is to come, and whether watchOS may show it.
    /// - Parameter asks: they are asked for it, where they never were
    private func settle(asks: Bool) {
        Task {
            if asks { await notices.allow() }
            await notices.check { (trips.ahead(now: time), time) }
            showSilence()
        }
    }
    /// Follow no more, wherever it was started.
    func end() {
        if trips.end(now: time) { tellEnd() }
        cancelAsk()
        look()
    }
    private func cancelAsk() {
        askRound += 1
        askTask?.cancel()
        askTask = nil
        isAsking = false
    }
    /// (should it get lost, the iPhone's next letter still has the trip, and it is told again)
    private func tellEnd() {
        let at = trips.ended?.at
        if !phone.ask(.end, at: at) { phone.leave(.end, at: at) }
    }
    /// (an "End" that still waits for the iPhone would end a trip that was begun there after it)
    private func putRight(_ t: Double) {
        if trips.putRight(clock: t - PhoneClock.steady) { phone.leave(.end, at: trips.ended?.at) }
    }

    // MARK: Now

    /// Goes through all of it for this moment, and again when it says something else. Also when the watch has found out that its clock was off, whoever asked (`WatchLine`).
    func look() {
        let t = time, steady = PhoneClock.steady
        // (it was ahead, and has been put right: nothing was asked for later than now)
        (asked.last, askedPhone) = (asked.last.map { min($0, t) }, min(askedPhone, t))
        putRight(t)
        if let again = trips.rebook(clock: t - steady, now: t) {
            if felt != nil { felt = t }
            carry(again, t)
        }
        if let from = felt {
            for n in trips.due(after: from, by: t) where isFelt { feel(n) }
            felt = t
        }
        // (only in front: in the background an iPhone in the pocket is out of reach too)
        aloneFrom = sight != .front || phone.isNear ? nil : aloneFrom ?? steady
        let alone = aloneFrom.map { steady - $0 }
        if trips.takeOver(alone: alone, now: t) { settle(asks: true) }
        trips.tidy(now: t)
        carry(trips.sync(texts, now: t, clock: t - steady), t)
        show(t)
        // (the complications read whose trip it is: kept before they are drawn)
        let isOthers = (trips.own != nil) != (kept.own != nil) || trips.broken?.title != kept.broken?.title
        if trips != kept { keep() }
        tell(t, isOthers: isOthers)
        clock?.cancel()
        clock = nil
        guard sight != .away else { return }
        let ask = isAsking ? nil : trips.nextAsk(asked, sight, now: t)
        if let ask, ask <= t { askTask = Task { await self.ask() } }
        if sight == .front, trips.asksPhone(last: askedPhone, now: t), phone.isNear {
            askedPhone = t
            phone.askForNews()
        }
        let later = [ask, trips.takesOver(alone: alone, now: t)].compactMap(\.self).filter { $0 > t }
        guard let next = (later + [trips.turn(after: t)].compactMap(\.self)).min() else { return }
        clock = Task { [weak self] in
            // (a moment later, so that it is past then)
            try? await Task.sleep(for: .seconds(next - t + 0.05), tolerance: .seconds(0.2))
            if !Task.isCancelled { self?.look() }
        }
    }

    private func keep() {
        trips.stamp(steady: PhoneClock.steady)
        store.keep(trips)
        kept = trips
    }
    private func carry(_ orders: [WatchTrips.Order], _ t: Double) {
        for order in orders {
            switch order {
            case .book(let n): if n.at <= t, isFelt { feel(n) } else { notices.book(n, now: t) }
            case .cancel(let id): notices.cancel(id)
            }
        }
    }
    /// In place of its notification.
    private func feel(_ n: WatchNotice) {
        notices.cancel(n.id)
        notices.feel(n)
    }

    /// (only what is another than before: each change draws the page again)
    private func show(_ t: Double) {
        let s = trips.shown(texts, now: t), off = store.clockError, said = s?.now.onPhone(ahead: off)
        if now != said { now = said }
        if words != s?.words { words = s?.words }
        if journey != s?.journey { journey = s?.journey }
        if isOwn != (trips.own != nil) { isOwn = trips.own != nil }
        if isStale != s?.isStale ?? false { isStale = s?.isStale ?? false }
        if s != nil { at = Date(timeIntervalSince1970: t - off) }
        showSilence()
    }
    private func showSilence() {
        let s = trips.isTelling && notices.isDenied
        if isSilent != s { isSilent = s }
    }

    /// The complications have the trip as the followed one, wherever it was started, and after it the saved ones.
    /// - Parameter isOthers: the same rides may be the watch's own by now, or the iPhone's, or that knows of something wrong with them
    private func tell(_ t: Double, isOthers: Bool) {
        let trip = trips.followed(now: t), before = store.journeys
        let all = [trip].compactMap(\.self) + saved.filter { s in trip.map { !WatchTripRules.isSame($0, s) } ?? true }
        // (when it was heard of is no reason to draw them again, before they would call it old)
        func rides(_ all: [OutsideJourney]) -> [OutsideJourney] {
            all.map { var j = $0; (j.asOf, j.newest) = (nil, nil); return j }
        }
        let asOf = trip?.asOf ?? 0, isOther = store.tell(all) && rides(store.journeys) != rides(before)
        guard isOther || isOthers || asOf - (trips.drawn ?? 0) >= WatchFaceTrips.oldS / 2 else { return }
        if trips.drawn ?? 0 != asOf {
            trips.drawn = asOf
            keep()
        }
        WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.nextTrip)
        if isOther || isOthers { WidgetCenter.shared.invalidateRelevance(ofKind: OutsideKind.nextTrip) }
    }

    // MARK: Live times

    private func ask() async {
        let sent = time, errorBefore = store.clockError, round = askRound
        guard !isAsking, let j = trips.asking(now: sent) else { return }
        isAsking = true
        asked.isHasty = false
        do {
            let rides = try await OutsideTrip.load(j, engine: engine, send: WatchAsks.send)
            guard askRound == round else { return }
            // (the clock it was sent by may have been put right by the answer)
            let at = sent + (store.clockError - errorBefore)
            trips.took(OutsideHeard(rides: rides, at: at, tried: at))
            asked.fails = 0
        } catch {
            guard askRound == round else { return }
            asked.fails += 1
        }
        (asked.last, isAsking, askTask) = (time, false, nil)
        look()
    }
    private func hearComplications() {
        if let h = store.heard[OutsideJourney.followed] { trips.took(h) }
    }

    // MARK: Out of sight

    /// Has watchOS wake the app, a few times an hour at most: there is one such wake-up for the whole app, a new one takes the place of the one before.
    private func refreshLater() {
        guard let next = trips.nextRefresh(now: time) else { return }
        WKApplication.shared().scheduleBackgroundRefresh(
            withPreferredDate: Date(timeIntervalSince1970: next - store.clockError),
            userInfo: Self.refreshID as NSString
        ) { _ in }
    }
    /// watchOS has woken the app, for a few seconds: the live times, and with them the notifications.
    func refresh() async {
        // (first the next one: watchOS may end the app before there is an answer)
        refreshLater()
        hearComplications()
        // (one that was still open when the app was put to sleep gets no answer any more)
        cancelAsk()
        look()
        await ask()
        refreshLater()
    }
}
