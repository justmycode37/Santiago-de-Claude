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
    /// The iPhone follows it, and knows where one is; else it goes by the times.
    private(set) var isPhones = false
    /// Nothing new has come for a while.
    private(set) var isStale = false
    /// When this was looked at, by the watch's clock: for `\.shownAt`. "24 min" becomes "4:12" and the traveller moves on along the line with it, also where `now` stays the same.
    private(set) var at = Date.now

    /// Its name for watchOS, which wakes the app for it.
    static let refreshID = "trip"
    /// A first connection may take the server 15 s, the answers after it a tenth: whoever gives up before that has none all day.
    private static let timeoutS = 30.0
    /// The app's one connection to the engine.
    @ObservationIgnored var send: (URLRequest) async throws -> (Data, URLResponse) = OutsideBoard.send
    @ObservationIgnored let notices = TripNotices()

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
    /// Up to here what has come was felt; nil: not on screen.
    @ObservationIgnored private var felt: Double?
    @ObservationIgnored private var clock: Task<Void, Never>?

    init(store: OutsideStore, phone: PhoneLink) {
        (self.store, self.phone, trips) = (store, phone, store.watchTrips)
        kept = trips
        notices.attach()
    }

    /// The timetable's time.
    private var time: Double { Date.now.timeIntervalSince1970 + store.clockError }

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
            felt = sight == .front ? time : nil
            if sight == .front {
                asked.isHasty = true
                // (a complication may have asked meanwhile)
                hearComplications()
                Task { await notices.check { (trips.ahead(now: time), time) } }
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
        guard trips.own != nil else { return }
        Task {
            await notices.allow()
            await notices.check { (trips.ahead(now: time), time) }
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
        if !phone.ask(.end) { phone.leave(.end) }
    }

    // MARK: Now

    /// Goes through all of it for this moment, and again when it says something else.
    private func look() {
        let t = time
        if let from = felt {
            for n in trips.due(after: from, by: t) {
                notices.cancelPending(n.id)
                notices.feel(n)
            }
            felt = t
        }
        trips.tidy(now: t)
        for order in trips.sync(texts, now: t) {
            switch order {
            case .book(let n):
                if n.at <= t, sight == .front {
                    notices.cancelPending(n.id)
                    notices.feel(n)
                } else {
                    notices.book(n, now: t)
                }
            case .cancel(let id): notices.cancel(id)
            }
        }
        show(t)
        tell(t)
        if trips != kept { store.keep(trips); kept = trips }
        clock?.cancel()
        clock = nil
        guard sight != .away else { return }
        let ask = isAsking ? nil : trips.nextAsk(asked, sight, now: t)
        if let ask, ask <= t { askTask = Task { await self.ask() } }
        if sight == .front, trips.asksPhone(last: askedPhone, now: t), phone.isNear {
            askedPhone = t
            phone.askForNews()
        }
        guard let next = [trips.turn(after: t), ask.flatMap { $0 > t ? $0 : nil }].compactMap(\.self).min()
        else { return }
        clock = Task { [weak self] in
            // (a moment later, so that it is past then)
            try? await Task.sleep(for: .seconds(next - t + 0.05), tolerance: .seconds(0.2))
            if !Task.isCancelled { self?.look() }
        }
    }

    /// (only what is another than before: each change draws the page again)
    private func show(_ t: Double) {
        let s = trips.shown(texts, now: t), off = store.clockError, said = s?.now.onPhone(ahead: off)
        if now != said { now = said }
        if words != s?.words { words = s?.words }
        if journey != s?.journey { journey = s?.journey }
        if isPhones != s?.isPhones ?? false { isPhones = s?.isPhones ?? false }
        if isStale != s?.isStale ?? false { isStale = s?.isStale ?? false }
        if s != nil { at = Date(timeIntervalSince1970: t - off) }
    }

    /// The complications have the trip as the followed one, wherever it was started, and after it the saved ones.
    private func tell(_ t: Double) {
        let trip = trips.followed(now: t), before = store.journeys
        let all = [trip].compactMap(\.self) + saved.filter { s in trip.map { !WatchTripRules.isSame($0, s) } ?? true }
        guard store.tell(all) else { return }
        // (when it was heard of is no reason to draw them again)
        func rides(_ all: [OutsideJourney]) -> [OutsideJourney] {
            all.map { var j = $0; j.asOf = nil; return j }
        }
        if rides(store.journeys) != rides(before) { WidgetCenter.shared.reloadTimelines(ofKind: OutsideKind.nextTrip) }
    }

    // MARK: Live times

    private func ask() async {
        let sent = time, errorBefore = store.clockError, round = askRound
        guard !isAsking, let j = trips.asking(now: sent) else { return }
        isAsking = true
        asked.isHasty = false
        do {
            let rides = try await OutsideTrip.load(j, engine: engine) { [send, store] request in
                var request = request
                request.timeoutInterval = Self.timeoutS
                let sent = PhoneClock.steady, (data, response) = try await send(request)
                Self.compare(store, response, tookS: PhoneClock.steady - sent)
                return (data, response)
            }
            guard askRound == round else { return }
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
    /// The watch's clock beside the engine's: nobody else on the watch looks.
    private static func compare(_ store: OutsideStore, _ response: URLResponse, tookS: Double) {
        let date = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Date"), now = PhoneClock.wall
        if let e = WatchTripRules
            .clockError(date: date, sent: now - tookS, received: now, was: store.clockError)
        {
            store.tell(clockError: e)
        }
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
        look()
        await ask()
        refreshLater()
    }
}
