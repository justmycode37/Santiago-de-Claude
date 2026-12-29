import Foundation
import Observation
import UIKit

/// Tells the watch what only the iPhone knows, and does what it asks (docs/watch.md, "Between iPhone and watch"). Without a watch that has the app it looks at
/// nothing. What the followed trip says it takes from the trip itself, not from the Live Activity: that may be switched off, or swiped away.
final class WatchTeller {
    private let app: AppModel
    private let tracking: TrackingStore
    private let search: SearchStore
    private let store: OutsideStore
    private let defaults: UserDefaults
    private let post: WatchPost
    private let open: WatchOpener

    private var following: WatchFollowing {
        didSet {
            guard following.followed != oldValue.followed else { return }
            defaults.set(following.followed.flatMap { try? JSONEncoder().encode($0) }, forKey: Self.key)
        }
    }
    static let key = "santiago.watch.followed"
    private var pace = WatchPace(isNews: WatchTeller.isNews)
    /// Of the messages while the watch app is in front.
    private var tripPace = ActivityPace()
    private var isWatching = false, hasGone = false
    /// When the live times of the followed trip were heard last, as its rides were written down (`OutsideJourneys.follow`).
    private var heard: Double?
    private var watching: Task<Void, Never>?
    private var observer: (any NSObjectProtocol)?
    private var looking: Task<Void, Never>?
    private var lookAt: ContinuousClock.Instant?
    private var loop: Task<Void, Never>?

    init(
        app: AppModel,
        tracking: TrackingStore,
        search: SearchStore,
        store: OutsideStore = .shared,
        defaults: UserDefaults = .standard,
        post: WatchPost = WatchLink.shared,
        open: WatchOpener = WatchOpener()
    ) {
        (self.app, self.tracking, self.search, self.store, self.defaults, self.post, self.open) = (
            app,
            tracking,
            search,
            store,
            defaults,
            post,
            open
        )
        following = WatchFollowing(defaults.data(forKey: Self.key)
            .flatMap { try? JSONDecoder().decode(WatchFollowed.self, from: $0) })
        post.teller = self
    }

    // MARK: The line

    /// A watch has come or gone, has the app now, or has it in front.
    func lineChanged() {
        guard post.isThere else { return rest() }
        if !isWatching {
            isWatching = true
            // (one that was away may be another watch, or have the app anew: it gets everything)
            pace.found(WatchParcel.open(post.kept, WatchParcel.news))
            if hasGone { pace.forget() }
            // (what the app tells its widgets, the watch has too: the words, the engine, the journeys, the stop opened last)
            observer = NotificationCenter.default.addObserver(
                forName: UserDefaults.didChangeNotification,
                object: store.defaults,
                queue: .main
            ) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
            watching = Task { [weak self] in
                for await _ in Observations({ [weak self] in self?.own }) { self?.look() }
            }
            look(in: 0)
        }
        goRound()
    }
    private func rest() {
        guard isWatching else { return }
        (isWatching, hasGone) = (false, true)
        for task in [watching, looking, loop] { task?.cancel() }
        if let observer { NotificationCenter.default.removeObserver(observer) }
        (watching, looking, loop, observer, lookAt) = (nil, nil, nil, nil, nil)
    }

    // MARK: Everything

    /// What the widgets are not told, and only the watch gets.
    private nonisolated struct Own: Equatable, Sendable {
        var places: [OutsidePlace], spots: [String: WatchSpot], starred: [OutsideStop], options: Data, lessOutside: Bool
    }
    private var own: Own {
        let saved = search.saved.list.map { (place: OutsidePlace($0), p: $0.p, isStar: $0.role == .fav) }
        return Own(
            places: saved.map(\.place),
            spots: Dictionary(saved.map { (
                $0.place.id,
                WatchSpot(latitude: $0.p.lat, longitude: $0.p.lon, id: $0.p.kanteID)
            ) }) { a, _ in a },
            starred: saved.filter(\.isStar).compactMap { OutsideStop($0.p.searchResult.appPlace) },
            options: (try? app.settings.settings.planOptions.serializedData()) ?? Data(),
            lessOutside: app.settings.settings.lessOutside
        )
    }

    /// Everything the watch may know, as it is now; nil: the app has not been opened yet.
    func news() -> WatchNews? {
        guard var state = store.told else { return nil }
        let own = own, now = pace.stamp(tracking.now), last = store.lastStop
        // (as they are saved at this moment: one that was removed is gone from the watch with the next letter)
        state.places = own.places
        return WatchNews(
            at: now,
            state: state,
            words: .own,
            spots: own.spots,
            journeys: store.journeys,
            heard: following.isOn == nil ? pace.told?.heard : heard,
            stops: WatchNews.stops(last: last, starred: own.starred),
            last: last,
            options: own.options,
            lessOutside: own.lessOutside,
            trip: trip(now)
        )
    }

    /// Something may be new. Changes come together (a language that is just being fetched in pieces), so it waits a moment for the others.
    private func look(in s: Double = 1) {
        guard isWatching else { return }
        let at = ContinuousClock.now + .seconds(s)
        if let lookAt, lookAt <= at { return }
        looking?.cancel()
        lookAt = at
        looking = Task { [weak self] in
            try? await Task.sleep(until: at, clock: .continuous)
            guard !Task.isCancelled, let self else { return }
            lookAt = nil
            tell()
        }
    }
    private func tell() {
        guard post.isThere, let news = news(), let wait = pace.wait(news, now: Self.uptime) else { return }
        guard wait <= 0 else { return look(in: wait) }
        let parcel = WatchParcel.pack(news.fitted(WatchNews.contextMost), as: WatchParcel.news)
        guard !parcel.isEmpty else { return }
        do {
            try post.keep(parcel)
            pace.told(news, now: Self.uptime)
        } catch { look(in: 60) }
    }
    /// What the Live Activity too says at once: at the same moment, its pace knows of nothing else.
    private nonisolated static func isNews(_ new: TripNow, after old: TripNow) -> Bool {
        var pace = ActivityPace()
        pace.told(old, now: 0)
        return pace.isDue(new, now: 0)
    }
    private static var uptime: Double { ProcessInfo.processInfo.systemUptime }

    // MARK: The trip

    /// The followed trip as it changes; nil: none is any more (`TrackingStore.tellOutside`).
    func follow(_ trip: JourneyTimeline?) {
        let was = following
        following.follow(trip?.journey.ridesKey, now: tracking.now)
        heard = trip?.heard(now: tracking.now)
        guard post.isThere else { return }
        guard trip == nil else {
            if was.isOn != true || was.followed?.since != following.followed?.since { goRound() }
            return look(in: 0)
        }
        // (over: said at once, for the app may be put to sleep right after)
        guard was.followed != nil || was.isOn == true else { return }
        tell()
        if post.isReachable { say(WatchTripWord(at: pace.stamp(tracking.now), trip: nil)) }
        goRound()
    }

    /// What it says now, as the Live Activity would, but by the timetable's clock, as all times here: the watch has its own way to its own.
    private func trip(_ now: Double) -> WatchTrip? {
        guard following.isOn == true, let f = tracking.follower, let g = tracking.guidance else {
            // (the app was ended on the way and iOS has started it again, for the watch, say: the trip goes on once it is opened. Until then the watch keeps what it
            // was told, with its age)
            guard following.isOn == nil, following.followed != nil, let last = pace.told?.trip,
                  last.now.end.timeIntervalSince1970 > now else { return nil }
            return last
        }
        return WatchTrip(
            at: now,
            now: TripNow(f, g, stale: tracking.stale?.text, now: tracking.now),
            words: .own(destination: f.trip.destination),
            since: following.followed?.since,
            rides: following.followed?.rides
        )
    }

    /// While the watch app is in front it hears of the trip as soon as something is new, at the Live Activity's pace.
    private func goRound() {
        loop?.cancel()
        loop = nil
        guard post.isReachable, following.isOn == true else { return }
        tripPace.reset()
        loop = Task { [weak self] in
            while !Task.isCancelled, self?.sayTrip() == true { try? await Task.sleep(for: .seconds(1)) }
        }
    }
    private func sayTrip() -> Bool {
        guard post.isReachable, following.isOn == true else { return false }
        if let trip = trip(pace.stamp(tracking.now)), tripPace.isDue(trip.now, now: Self.uptime) {
            say(WatchTripWord(at: trip.at, trip: trip))
            tripPace.told(trip.now, now: Self.uptime)
        }
        return true
    }
    private var message: [String: Any] {
        news().map { WatchParcel.pack($0.fitted(WatchNews.messageMost), as: WatchParcel.news) } ?? [:]
    }
    private func say(_ word: WatchTripWord) {
        let message = WatchParcel.pack(word, as: WatchParcel.trip)
        if !message.isEmpty { post.say(message) }
    }

    // MARK: What it asks

    func take(_ asked: WatchAsked) {
        switch asked.what {
        case .news:
            if let answer = asked.answer { return answer(message) }
            pace.forget()
            look(in: 0)
        case .end:
            Task {
                // (another one is under way by now: that goes on, and the watch hears of it)
                if following.isMeant(at: asked.at) { await TripActivityActions.end?() }
                asked.answer?(message)
            }
        case .open(let link):
            Task {
                if !WatchAsk.isOld(at: asked.at, now: tracking.now) {
                    await open.open(link, named: await name(of: link))
                }
                asked.answer?([:])
            }
        }
    }
    private func name(of link: OutsideLink) async -> String? {
        if let name = news()?.name(of: link) { return name }
        guard case .board(let uic) = link, let n = Int(uic) else { return nil }
        return await (app.stops as? StopStore)?.load()?.pack.stop(uic: n)?.name
    }
}
