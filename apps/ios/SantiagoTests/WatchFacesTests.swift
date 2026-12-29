// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// Pure logic for Apple Watch complications, Smart Stack relevance, recommendations, labels and stop lookup without PlatformPack.
struct WatchFacesTests {
    private let noon = 1_800_000_000.0
    private let min = 60.0
    private let w = OutsideWords.own

    private func at(_ minutes: Double) -> Double {
        noon + minutes * min
    }

    private func ride(
        _ label: String,
        _ from: String,
        _ to: String,
        _ dep: Double,
        _ arr: Double,
        platform: String? = "2",
        _ change: (inout OutsideJourney.Ride) -> Void = { _ in }
    ) -> OutsideJourney.Ride {
        var r = OutsideJourney.Ride(
            label: label,
            category: String(label.prefix { $0.isLetter }),
            number: String(label.drop { !$0.isNumber }),
            operator: "SBB",
            toward: "Rapperswil",
            from: from,
            to: to,
            dep: at(dep),
            arr: at(arr),
            platform: platform,
            ask: "st:\(label)|\(Int(at(dep)))"
        )
        change(&r)
        return r
    }

    /// Leave at +10, S3 +20..+34, IC 8 +43..+99 (platform 7), arrive +105.
    private func journey(
        _ id: String = "a",
        shift: Double = 0,
        first: (inout OutsideJourney.Ride) -> Void = { _ in },
        second: (inout OutsideJourney.Ride) -> Void = { _ in }
    ) -> OutsideJourney {
        OutsideJourney(
            id: id,
            rides: [
                ride("S3", "Münchenbuchsee", "Bern", 20 + shift, 34 + shift, first),
                ride("IC 8", "Bern", "Zürich HB", 43 + shift, 99 + shift, platform: "7", second),
            ],
            before: 10 * min,
            after: 6 * min,
            destination: "Uster",
            day: "Tue 8 Dec"
        )
    }

    private func store(open: Bool = true) -> OutsideStore {
        nonisolated struct FixedLock: KeptLock {
            let state: KeptState
            var isReal: Bool { state == .open }
            func leave() {}
        }
        return OutsideStore(
            defaults: UserDefaults(suiteName: "watch-faces-tests-\(UUID().uuidString)")!,
            lock: FixedLock(state: open ? .open : .locked)
        )
    }

    // MARK: - Smart Stack relevance

    @Test func tripRelevanceWindowsFollowPriorityAndClockError() {
        let later = journey("later", shift: 180)
        let soon = journey("soon", shift: 60) // leave +70, arrive +165
        let followed = journey(OutsideJourney.followed, shift: 120) // leave +130, arrive +225
        let ended = journey("ended", shift: -200)

        // Watch-started trip (`watchTrips.own != nil`) surfaces immediately and has top priority.
        var ownTrips = WatchTrips()
        _ = ownTrips.start(followed, isPhoneNear: false, now: noon)

        let windows = WatchRelevance.tripWindows(
            of: [later, ended, soon, followed],
            watchTrips: ownTrips,
            now: noon,
            clockError: 30
        )
        #expect(windows.count == 3)
        // Followed journey started on the watch comes first and starts immediately (min(now, leave - 45 min)).
        #expect(windows[0] == .init(start: noon - 30, end: followed.arrive - 30, isScheduled: true))
        // Saved journeys follow in chronological order, starting 45 min before leaving.
        #expect(windows[1] == .init(
            start: soon.leave - WatchRelevance.tripLeadS - 30,
            end: soon.arrive - 30,
            isScheduled: true
        ))
        #expect(windows[2] == .init(
            start: later.leave - WatchRelevance.tripLeadS - 30,
            end: later.arrive - 30,
            isScheduled: true
        ))
    }

    @Test func phoneFollowedTripDoesNotDoubleWithLiveActivityInSmartStack() throws {
        let phoneFollowed = journey(OutsideJourney.followed, shift: 10)
        let sameSaved = journey("same", shift: 10)
        let eveningSaved = journey("evening", shift: 240)

        var phoneTrips = WatchTrips()
        let news = WatchNews(at: noon, state: .none, words: .own, journeys: [phoneFollowed, eveningSaved])
        _ = phoneTrips.hear(news, now: noon)
        #expect(phoneTrips.own == nil && phoneTrips.phones != nil)

        // The iPhone's Live Activity already owns `phoneFollowed` (and any duplicate saved copy of the same trip).
        let windows = WatchRelevance.tripWindows(
            of: [phoneFollowed, sameSaved, eveningSaved],
            watchTrips: phoneTrips,
            now: noon
        )
        #expect(windows.count == 1)
        let only = try #require(windows.first)
        #expect(only == .init(
            start: eveningSaved.leave - WatchRelevance.tripLeadS,
            end: eveningSaved.arrive,
            isScheduled: true
        ))
        #expect(WatchRelevance.tripScore(of: [phoneFollowed, eveningSaved], watchTrips: phoneTrips, now: noon) == nil)
    }

    @Test func tripRelevanceScoresDistinguishFollowedTroubleSoonAndFar() {
        let saved = journey("a", shift: 90) // leave +100, arrive +195
        let followed = journey(OutsideJourney.followed, shift: 90)
        let cancelled = journey("c", shift: 90, first: { $0.trouble = .cancelled })
        var ownTrips = WatchTrips()
        _ = ownTrips.start(followed, isPhoneNear: false, now: noon)

        #expect(WatchRelevance.tripScore(of: [saved], now: noon)?.score == 20)
        #expect(WatchRelevance.tripScore(of: [saved], now: at(-30)) == nil) // > 2 h before leave
        #expect(WatchRelevance.tripScore(of: [saved], now: at(60))?.score == 80) // within 45 min of leave
        #expect(WatchRelevance.tripScore(of: [saved], now: at(120))?.score == 80) // under way
        #expect(WatchRelevance.tripScore(of: [followed], watchTrips: ownTrips, now: noon)?.score == 100)
        #expect(
            WatchRelevance.tripScore(of: [followed], now: noon) == nil,
            "iPhone-followed trip yields to Live Activity"
        )
        #expect(WatchRelevance.tripScore(of: [cancelled], now: noon)?.score == 100)
        #expect(WatchRelevance.tripScore(of: [saved], now: at(60), isLast: true) == nil)
        #expect(WatchRelevance.tripScore(of: [saved], now: at(60), isLocked: true) == nil)
        #expect(WatchRelevance.tripScore(of: [], now: noon) == nil)
    }

    @Test func boardRelevanceScoresSkipCancelledAndZeroOutWhenEmptyOrLocked() {
        let now = Date(timeIntervalSince1970: noon)
        func dep(_ m: Double, cancelled: Bool = false) -> OutsideDeparture {
            OutsideDeparture(
                dep: UInt32(at(m)),
                aimed: UInt32(at(m)),
                live: true,
                cancelled: cancelled,
                category: "S",
                number: "15",
                operator: "SBB",
                to: "Rapperswil",
                platform: "2",
                kind: .platform
            )
        }
        let imminent = KeptBoard(departures: [dep(2, cancelled: true), dep(10)], at: now, tried: now)
        let later = KeptBoard(departures: [dep(40)], at: now, tried: now)
        let allOff = KeptBoard(departures: [dep(5, cancelled: true)], at: now, tried: now)

        #expect(WatchRelevance.boardScore(of: imminent, now: now)?.score == 60)
        #expect(WatchRelevance.boardScore(of: later, now: now)?.score == 15)
        #expect(WatchRelevance.boardScore(of: allOff, now: now) == nil)
        #expect(WatchRelevance.boardScore(of: imminent, now: now, isLocked: true) == nil)
        #expect(WatchRelevance.boardScore(of: nil, now: now) == nil)
    }

    @Test func departuresPinsDeduplicateValidateAndCap() {
        let bern = OutsideStop(uic: "8507000", name: "Bern")
        let uster = OutsideStop(uic: "8503125", name: "Uster")
        let foreign = OutsideStop(uic: "8000105", name: "Frankfurt")
        let pins = [
            WatchStopPin(stop: bern, latitude: 46.949, longitude: 7.439),
            WatchStopPin(stop: bern, latitude: 46.949, longitude: 7.439),
            WatchStopPin(stop: foreign, latitude: 50.107, longitude: 8.663),
            WatchStopPin(stop: uster, latitude: 0, longitude: 0),
            WatchStopPin(stop: uster, latitude: .nan, longitude: 8.718),
            WatchStopPin(stop: uster, latitude: 47.350, longitude: 8.718),
            WatchStopPin(stop: OutsideStop(uic: "8503000", name: "Zürich HB"), latitude: 47.378, longitude: 8.540),
            WatchStopPin(stop: OutsideStop(uic: "8500010", name: "Basel SBB"), latitude: 47.547, longitude: 7.589),
            WatchStopPin(stop: OutsideStop(uic: "8501008", name: "Genève"), latitude: 46.210, longitude: 6.142),
        ]
        let filtered = WatchRelevance.departuresPins(pins: pins)
        #expect(filtered.map(\.stop.uic) == ["8507000", "8503125", "8503000", "8500010"])
    }

    @Test func placesRelevancePairsInferredLocationsAndValidWays() {
        let home = OutsidePlace(
            id: OutsidePlace.home,
            role: .home,
            title: "Home",
            detail: "Uster",
            symbol: AppSymbol.house
        )
        let work = OutsidePlace(id: OutsidePlace.work, role: .work, title: "Work", detail: "Bern", symbol: "briefcase")
        let star = OutsidePlace(id: "s1", role: .star, title: "Gym", detail: "", symbol: "star")

        let inferred = WatchRelevance.inferredPlaces(in: [star, work, home])
        #expect(inferred == [.init(place: home, atWork: true), .init(place: work, atWork: false)])
        #expect(WatchRelevance.inferredPlaces(in: [star]).isEmpty)

        let ride = OutsideWay.Ride(
            dep: at(25),
            category: "S",
            number: "15",
            operator: "SBB",
            toward: "Rapperswil",
            stop: "Stettbach"
        )
        let activeWays = OutsideWays(ways: [OutsideWay(leave: at(15), arrive: at(55), ride: ride)], asked: noon)
        let expiredWays = OutsideWays(ways: [OutsideWay(leave: at(-10), arrive: at(20), ride: ride)], asked: at(-30))

        let windows = WatchRelevance.placeWayWindows(
            of: [OutsidePlace.home: activeWays, OutsidePlace.work: expiredWays],
            places: [home, work],
            now: noon,
            clockError: 10
        )
        #expect(windows.count == 1)
        #expect(windows[0].place == home)
        #expect(windows[0].window == .init(start: noon - 10, end: at(15) - 10, isScheduled: false))
        #expect(WatchRelevance.placeScore(hasWay: true, leave: at(15), now: noon)?.score == 40)
        #expect(WatchRelevance.placeScore(hasWay: true, leave: at(60), now: noon)?.score == 15)
        #expect(WatchRelevance.placeScore(hasWay: false, leave: nil, now: noon) == nil)
        #expect(WatchRelevance.placeScore(hasWay: true, leave: at(15), now: noon, isLocked: true) == nil)
    }

    // MARK: - Recommendations

    @Test func departuresRecommendationsIncludeDynamicThenStarredThenLastStop() {
        let bern = OutsideStop(uic: "8507000", name: "Bern")
        let uster = OutsideStop(uic: "8503125", name: "Uster")
        let zurich = OutsideStop(uic: "8503000", name: "Zürich HB")

        let list = WatchRecommendations.departures(stops: [bern, uster, bern], lastStop: zurich, words: w)
        #expect(list.map(\.stop) == [nil, bern, uster, zurich])
        #expect(list.map(\.title) == [w.departures, "Bern", "Uster", "Zürich HB"])

        // When lastStop is already starred it is not offered twice.
        let dedup = WatchRecommendations.departures(stops: [bern, uster], lastStop: bern, words: w)
        #expect(dedup.map(\.stop) == [nil, bern, uster])

        // Limit caps the number of pinned stops after the dynamic choice.
        let capped = WatchRecommendations.departures(stops: [bern, uster, zurich], lastStop: nil, words: w, limit: 2)
        #expect(capped.count == 3 && capped.map(\.stop) == [nil, bern, uster])
    }

    @Test func placesRecommendationsPrioritizeSetRolesThenStarsThenUnsetRoles() {
        var state = OutsideState.none
        let empty = WatchRecommendations.places(state: state)
        #expect(empty.map(\.place.id) == [OutsidePlace.home, OutsidePlace.work])
        #expect(empty.map(\.place.symbol) == [AppSymbol.house, "briefcase"])

        state.places = [
            OutsidePlace(
                id: OutsidePlace.home,
                role: .home,
                title: "Zuhause",
                detail: "Uster",
                symbol: AppSymbol.house
            ),
            OutsidePlace(id: "s1", role: .star, title: "Klettern", detail: "", symbol: "star"),
            OutsidePlace(id: "s2", role: .star, title: "See", detail: "", symbol: "water.waves"),
        ]
        let mixed = WatchRecommendations.places(state: state)
        #expect(mixed.map(\.place.id) == [OutsidePlace.home, "s1", "s2", OutsidePlace.work])
        #expect(mixed.map(\.title) == ["Zuhause", "Klettern", "See", state.words.work])
    }

    // MARK: - Watch face labels

    @Test func shortStopStripsTownPrefixCleanly() {
        #expect(WatchFaceLabels.shortStop("Bern, Weissenbühl") == "Weissenbühl")
        #expect(WatchFaceLabels.shortStop("Zürich HB") == "Zürich HB")
        #expect(WatchFaceLabels.shortStop("Bern, ") == "Bern, ")
    }

    @Test func tripLabelsCoverAllPhasesIncludingPlatformChangesAndTrouble() {
        let j = journey()
        // Before trip (walking to station)
        let ahead = j.said(w, now: at(0))
        #expect(WatchFaceLabels.tripCircle(ahead, stop: j.stop(now: at(0))).text == "S3")
        #expect(WatchFaceLabels.tripCorner(
            now: ahead,
            stop: j.stop(now: at(0)),
            says: w.noJourney,
            isRightToLeft: false
        )
            == "S3 · Münchenbuchsee")
        #expect(WatchFaceLabels.tripInline(now: ahead, says: w.noJourney, isRightToLeft: false)
            == ["\(ahead.untilText!) Münchenbuchsee"])

        // On board first ride with connecting train
        let onBoard = j.said(w, now: at(25))
        #expect(WatchFaceLabels.tripCorner(
            now: onBoard,
            stop: j.stop(now: at(25)),
            says: w.noJourney,
            isRightToLeft: false
        )
            == "Bern · IC 8")

        // Changing at platform 7: inline MUST include the platform number!
        let changing = j.said(w, now: at(36))
        #expect(WatchFaceLabels.tripCorner(
            now: changing,
            stop: j.stop(now: at(36)),
            says: w.noJourney,
            isRightToLeft: false
        )
            == "IC 8 · Platform 7")
        #expect(WatchFaceLabels.tripInline(now: changing, says: w.noJourney, isRightToLeft: false)
            == ["\(changing.untilText!) Platform 7"])

        // On last ride (no further connection)
        let lastRide = j.said(w, now: at(60))
        #expect(WatchFaceLabels.tripCorner(
            now: lastRide,
            stop: j.stop(now: at(60)),
            says: w.noJourney,
            isRightToLeft: false
        )
            == "Zürich HB")

        // Tomorrow
        let tomorrow = j.said(w, now: at(-24 * 60))
        #expect(WatchFaceLabels.tripCorner(
            now: tomorrow,
            stop: j.stop(now: at(-24 * 60)),
            says: w.noJourney,
            isRightToLeft: false
        )
            == "S3 · Tomorrow")

        // Cancelled ride
        let off = journey(second: { $0.trouble = .cancelled }).said(w, now: at(0))
        #expect(WatchFaceLabels.tripCorner(now: off, stop: j.stop(now: at(0)), says: w.noJourney, isRightToLeft: false)
            == "IC 8 is cancelled")
        #expect(WatchFaceLabels.tripInline(now: off, says: w.noJourney, isRightToLeft: false)
            == ["IC 8 is cancelled"])

        // Empty
        #expect(WatchFaceLabels.tripCorner(now: nil, stop: .init(name: ""), says: w.noJourney, isRightToLeft: false)
            == w.noJourney)
        #expect(WatchFaceLabels.tripInline(now: nil, says: w.noJourney, isRightToLeft: false) == [w.noJourney])
    }

    /// The circle has the minutes until they get off: under them stands that stop, not the line after it.
    @Test func theCircleNamesWhatItsMinutesAreAbout() {
        let j = journey()
        func circle(_ m: Double) -> String {
            let label = WatchFaceLabels.tripCircle(j.said(w, now: at(m)), stop: j.stop(now: at(m)))
            return label.isStop ? "stop: \(label.text)" : label.text
        }
        #expect(circle(0) == "S3" && circle(15) == "S3")
        // (a stop is hidden while the watch is locked)
        #expect(circle(25) == "stop: Bern" && circle(36) == "IC 8" && circle(60) == "stop: Zürich HB")
        #expect(circle(102) == "stop: Uster", "the last walk")
    }

    // MARK: - Another day

    @Test func aTripOnAnotherDayNamesItInEveryFamily() {
        #expect(WatchFaceLabels.shortDay("Thu 31 Dec") == "Thu 31" && WatchFaceLabels
            .shortDay("Tomorrow") == "Tomorrow")
        #expect(WatchFaceLabels.shortDay("Do., 31. Dez.") == "Do 31" && WatchFaceLabels
            .shortDay("jeu. 31 déc.") == "jeu 31")

        let j = journey(), now = at(-50 * 60), n = j.said(w, now: now), stop = j.stop(now: now)
        #expect(n.day == "Tue 8 Dec")
        #expect(WatchFaceLabels.tripCircle(n, stop: stop).text == "Tue 8")
        #expect(WatchFaceLabels.tripCorner(now: n, stop: stop, says: "", isRightToLeft: false) == "S3 · Tue 8 Dec")
        let line = WatchFaceLabels.tripInline(now: n, says: "", isRightToLeft: false)
        #expect(line.first == "Tue 8 Dec \(n.untilText!) Münchenbuchsee" && line.last == "Tue 8 \(n.untilText!)")
        #expect(line.allSatisfy { $0.hasPrefix("Tue 8") })
        #expect(WatchFaceLabels.tripSpoken(n, w, isOld: false).contains("Tue 8 Dec"))

        // Cancelled, and not today.
        let trips = WatchFaceTrips([journey(first: { $0.trouble = .cancelled })], now: now)
        let off = trips.said(trips.all[0], WatchTexts(), now: now)
        #expect(off.now.tone == .trouble && off.now.day == "Tue 8 Dec")
        #expect(WatchFaceLabels.tripCircle(off.now, stop: off.stop).text == "Tue 8")
        #expect(WatchFaceLabels.tripCorner(now: off.now, stop: off.stop, says: "", isRightToLeft: false)
            == "Tue 8 · S3 is cancelled")
        #expect(WatchFaceLabels.tripInline(now: off.now, says: "", isRightToLeft: false)
            == ["Tue 8 · S3 is cancelled", "Tue 8 · S3"])
        #expect(WatchFaceLabels.tripSpoken(off.now, w, isOld: false).hasPrefix("S3 is cancelled, Tue 8 Dec "))
        // On the day itself there is none.
        #expect(trips.said(trips.all[0], WatchTexts(), now: at(0)).now.day == nil)
    }

    // MARK: - The followed trip

    @Test func aFollowedTripSaysWhatTheWatchAppSays() throws {
        let t = WatchTexts()
        func both(_ j: OutsideJourney, _ minutes: Double) throws -> (face: TripNow, app: TripNow) {
            var own = WatchTrips()
            _ = own.start(j, isPhoneNear: false, now: at(0))
            let followed = try #require(own.followed(now: at(minutes)))
            let trips = WatchFaceTrips([followed], trips: own, now: at(minutes))
            let next = try #require(trips.next(at(minutes)))
            return (trips.said(next, t, now: at(minutes)).now, try #require(own.shown(t, now: at(minutes))).now)
        }
        for m in [0.0, 12, 25, 33, 36, 60, 98, 102] {
            let n = try both(journey(), m)
            #expect(n.face == n.app, "\(m)")
        }
        // Known before it should have left: nobody is on it, also once its time is past.
        let off = try both(journey(first: { $0.trouble = .cancelled }), 25)
        #expect(off.face == off.app && off.face.tone == .trouble)
        // Time to get ready, and to get off.
        let near = try both(journey(), 33), there = try both(journey(), 33.9)
        #expect(near.face.tone == .getOff && near.face.isNow == nil && there.face == there.app)
        #expect(there.face.isNow == true)
        // Of a saved one nobody knows whether they are on it.
        let saved = WatchFaceTrips([journey()], now: at(33))
        #expect(saved.said(saved.all[0], t, now: at(33)).now.tone == .ride)
    }

    @Test func whatOnlyTheIPhoneKnowsToBeWrongIsSaidToo() throws {
        let j = journey(OutsideJourney.followed), t = WatchTexts(), day = Date(timeIntervalSince1970: noon)
        let word = TripNow(
            tone: .trouble,
            symbol: "exclamationmark.triangle",
            title: "Missed S3?",
            start: day,
            end: day,
            arrival: ""
        )
        var trips = WatchTrips()
        _ = trips.hear(WatchNews(at: at(22), state: .none, words: .own, journeys: [j], trip: WatchTrip(
            at: at(22), now: word, words: WatchTripRules.words(t, destination: j.destination)
        )), now: at(22))
        let followed = try #require(trips.followed(now: at(30))),
            faces = WatchFaceTrips([followed], trips: trips, now: at(30))
        #expect(faces.said(followed, t, now: at(30)).now.title == "Missed S3?")
    }

    @Test func aRideThatDoesNotRunIsRememberedWithoutTheApp() throws {
        let s = store(), t = WatchTexts(), j = journey()
        s.tell([j])
        var off = j.rides
        off[0].trouble = .cancelled
        s.keep(OutsideHeard(rides: off, at: at(5), tried: at(5)), of: j.id)
        let before = s.faceTrips(now: at(5))
        #expect(before.lost == [j.id: 0] && s.heard[j.id]?.lost == j.rides[0].ask)
        // Asked again after it should have left: it is still said not to run.
        s.keep(OutsideHeard(rides: off, at: at(25), tried: at(25), lost: s.heard[j.id]?.lost), of: j.id)
        let after = s.faceTrips(now: at(25))
        #expect(after.said(after.all[0], t, now: at(25)).now.tone == .trouble)
        // It runs after all.
        s.keep(OutsideHeard(rides: j.rides, at: at(26), tried: at(26), lost: s.heard[j.id]?.lost), of: j.id)
        #expect(s.faceTrips(now: at(26)).lost.isEmpty && s.heard[j.id]?.lost == nil)
    }

    @Test func whatTheIPhoneSaidOfARideThatDoesNotRunIsRememberedToo() {
        let s = store()
        var j = journey(first: { $0.trouble = .cancelled })
        j.asOf = at(5)
        s.tell([j])
        // The complication's own first answer comes after it should have left.
        s.keep(OutsideHeard(rides: j.rides, at: at(25), tried: at(25)), of: j.id)
        let trips = s.faceTrips(now: at(25))
        #expect(trips.lost == [j.id: 0] && s.heard[j.id]?.lost == j.rides[0].ask)
        #expect(trips.said(trips.all[0], WatchTexts(), now: at(25)).now.tone == .trouble)
    }

    @Test func thePictureChangesWhenItsTimesGetOldAndWhenItIsTimeToGetOff() {
        var j = journey(OutsideJourney.followed)
        j.asOf = noon
        let trips = WatchFaceTrips([j], now: noon), dates = trips.dates(from: noon), old = WatchFaceTrips.oldS
        #expect(dates.first == noon && dates.contains { $0 >= noon + old && $0 < noon + old + OutsideJourney.apartS })
        #expect(dates.contains(at(34) - WatchTripRules.soonS) && dates.contains(at(99) - WatchTripRules.soonS))
        #expect(zip(dates, dates.dropFirst()).allSatisfy { $1 - $0 >= OutsideJourney.apartS })
        #expect(dates.count <= OutsideJourney.maxEntries && (dates.last ?? 0) >= j.arrive)
        #expect(WatchFaceTrips([], now: noon).dates(from: noon) == [noon])
    }

    /// However many there are, the one that is drawn without a journey comes when the last of them is over, not before.
    @Test func ofManyPicturesTheLastOneStays() {
        let all = (0 ..< 8).map { i in
            var j = journey(i == 0 ? OutsideJourney.followed : "\(i)", shift: Double(i) * 107)
            j.asOf = noon + Double(i)
            return j
        }
        for n in 1 ... all.count {
            let some = Array(all.prefix(n)), dates = WatchFaceTrips(some, now: noon).dates(from: noon),
                every = OutsideJourney.dates(of: some, from: noon)
            #expect(dates.count <= OutsideJourney.maxEntries && (dates.last ?? 0) >= (every.last ?? 0), "\(n)")
            #expect(zip(dates, dates.dropFirst()).allSatisfy { $0 < $1 }, "\(n)")
        }
    }

    // MARK: - Old times

    @Test func oldTimesSayAsOfWhenTheyAre() {
        var j = journey()
        j.asOf = noon
        #expect(!WatchFaceTrips.isOld(j, now: at(19)) && WatchFaceTrips.isOld(j, now: at(20)))
        // Long before nothing is known but the timetable's times.
        #expect(!WatchFaceTrips.isOld(j, now: at(-90)))
        var unheard = j
        for i in unheard.rides.indices { unheard.rides[i].ask = nil }
        #expect(!WatchFaceTrips.isOld(unheard, now: at(5)))

        let age = OutsideWords.fill(w.asOf, OutsideClock.hm(Date(timeIntervalSince1970: noon)))
        func said(_ m: Double) -> (corner: String, line: [String], spoken: String) {
            let n = j.said(w, now: at(m)), stop = j.stop(now: at(m))
            return (
                WatchFaceLabels.tripCorner(now: n, stop: stop, says: "", isRightToLeft: false, isOld: true),
                WatchFaceLabels.tripInline(now: n, says: "", isRightToLeft: false, isOld: true),
                WatchFaceLabels.tripSpoken(n, w, isOld: true)
            )
        }
        let ahead = said(5), aboard = said(25), changing = said(36)
        #expect(ahead.corner == "S3 · \(age)" && ahead.line.allSatisfy { $0.hasSuffix(age) })
        #expect(aboard.corner == "Bern · \(age)")
        // (which platform to change to counts more in the corner; the one line has both, where there is room)
        #expect(changing.corner == "IC 8 · Platform 7" && changing.line.allSatisfy { $0.contains("Platform 7") })
        #expect(changing.line.first?.hasSuffix(age) == true)
        #expect([ahead, aboard, changing].allSatisfy { $0.spoken.hasSuffix(age) })
    }

    // MARK: - On a locked watch

    @Test func aLockedWatchReadsOutNoStop() {
        let names = ["Münchenbuchsee", "Bern", "Zürich", "Uster"]
        func isSilent(_ s: String) -> Bool {
            !s.isEmpty && names.allSatisfy { !s.contains($0) }
        }
        let j = journey()
        for m in [0.0, 15, 25, 36, 60, 102] {
            let n = j.said(w, now: at(m))
            #expect(isSilent(WatchFaceLabels.tripSpoken(n, w, isOld: false, isLocked: true)), "\(m)")
        }
        for why in [OutsideJourney.Ride.Trouble.cancelled, .from, .to] {
            let n = journey(second: { $0.trouble = why }).said(w, now: at(0))
            let spoken = WatchFaceLabels.tripSpoken(n, w, isOld: false, isLocked: true)
            #expect(isSilent(spoken) && spoken.contains("IC 8"), "\(why)")
        }
        let way = OutsideWay(leave: at(13), arrive: at(52), ride: .init(
            dep: at(19), category: "S", number: "15", operator: "SBB", toward: "Rapperswil", stop: "Bern"
        ))
        let place = WatchFaceLabels.placeLocked(title: nil, way: way, words: w, age: "As of 14:05")
        #expect(isSilent(place) && place.contains("S15") && place.hasSuffix("As of 14:05"))
        #expect(WatchFaceLabels.placeLocked(title: "Home", way: way, words: w, age: nil).hasPrefix("Home, "))
        #expect(WatchFaceLabels.placeLocked(title: nil, way: nil, words: w, age: nil) == w.plans)
        // (when they are there on foot goes by when they set out: of an earlier answer only how long it takes is said)
        let walk = OutsideWay(leave: at(0), arrive: at(12))
        #expect(WatchFaceLabels.placeLocked(title: "Home", way: walk, words: w, age: nil).contains(w.arrival))
        #expect(WatchFaceLabels.placeLocked(title: "Home", way: walk, words: w, age: "As of 14:05")
            == "Home, \(w.walk), 12 \(w.minutes), As of 14:05")
    }

    // MARK: - The ways to the saved places

    private let home = WatchSpot(latitude: 47.35, longitude: 8.72), gym = WatchSpot(latitude: 47.38, longitude: 8.54)
    private func kept(_ all: [OutsideJourney], chosen: String? = nil, at t: Double) -> KeptWays {
        KeptWays(ways: all, chosen: chosen, from: WatchSpot(latitude: 47.02, longitude: 7.45), at: t, tried: t)
    }

    @Test func theComplicationHasTheWaysTheAppHasFound() {
        let s = store(), spots = ["home": home, "gym": gym], key = WatchPlace.Key(to: home)
        let a = journey("a"), b = journey("b", shift: 15)
        #expect(s.tell(found: [key: kept([a, b], at: noon)], spots: spots, now: noon))
        #expect(s.ways.keys.sorted() == ["home"] && s.ways["home"]?.asked == noon)
        #expect(s.ways["home"]?.next(noon)?.leave == a.leave && s.ways["home"]?.next(at(12))?.leave == b.leave)
        #expect(s.ways["home"]?.next(noon)?.ride?.line.label == "S3")

        // The same again: it is not drawn again, and says how old its picture is.
        #expect(!s.tell(found: [key: kept([a, b], at: at(1.5))], spots: spots, now: at(1.5)))
        #expect(s.ways["home"]?.asked == noon)
        // Before it would call them old, and when something is different, it is.
        #expect(s.tell(found: [key: kept([a, b], at: at(5))], spots: spots, now: at(5)))
        let late = journey("a", first: { $0.late = 3; $0.dep += 180 })
        #expect(s.tell(found: [key: kept([late, b], at: at(5))], spots: spots, now: at(5)))
        #expect(s.ways["home"]?.next(at(5))?.ride?.late == 3)
        // The one after it is drawn ahead: that counts too.
        #expect(s.tell(found: [key: kept([late, journey("b", shift: 17)], at: at(6))], spots: spots, now: at(6)))

        // From a stop on the way: not those from here.
        #expect(s.tell(found: [WatchPlace.Key(to: home, from: gym): kept([a], at: at(6))], spots: spots, now: at(6)))
        #expect(s.ways.isEmpty)
        #expect(!s.tell(found: [:], spots: spots, now: at(6)))
        let locked = store(open: false)
        #expect(!locked.tell(found: [key: kept([a], at: noon)], spots: spots, now: noon))
    }

    @Test func theComplicationHasTheSameWayFirstAsTheApp() throws {
        let a = journey("a"), b = journey("b", shift: 15), off = journey("a", first: { $0.trouble = .cancelled })
        // The engine would take the later one.
        let chosen = try #require(OutsideWays(kept([a, b], chosen: "b", at: noon), now: noon))
        #expect(chosen.next(noon)?.leave == b.leave)
        // One that leaves later and is there before it does not push in, and is the next once it has left.
        var quick = journey("quick", shift: 2)
        quick.rides[quick.rides.count - 1].arr -= 4 * min
        let both = try #require(OutsideWays(kept([a, quick], chosen: "a", at: noon), now: noon))
        #expect(quick.arrive < a.arrive && both.next(noon)?.leave == a.leave)
        #expect(both.next(a.leave + OutsideJourney.grace + 1)?.leave == quick.leave)
        // One that does not work is none.
        #expect(try #require(OutsideWays(kept([off, b], at: noon), now: noon)).next(noon)?.leave == b.leave)
        #expect(OutsideWays(kept([off], at: noon), now: noon) == nil && OutsideWays(KeptWays(), now: noon) == nil)
        // On foot it is only that, and after three hours nothing.
        let walk = OutsideJourney(id: KeptWays.walk, rides: [], before: 11 * min, destination: "Home", day: "")
        let foot = try #require(OutsideWays(kept([a, walk], chosen: KeptWays.walk, at: noon), now: noon))
        #expect(foot.ways.count == 1 && foot.next(at(2))?.ride == nil && foot.next(at(2))?.arrive == at(13))
        #expect(OutsideWays(kept([walk], at: noon), now: at(181)) == nil)
    }

    @Test func aPlaceThatIsGoneOrHasMovedHasNoWays() {
        let s = store(), found = [WatchPlace.Key(to: home): kept([journey()], at: noon)]
        _ = s.tell(found: found, spots: ["home": home], now: noon)
        // Home and the other one have changed places: the ways go with where they lead.
        #expect(s.tell(found: found, spots: ["home": gym, "gym": home], now: noon) && s.ways.keys.sorted() == ["gym"])
        #expect(s.tell(found: found, spots: [:], now: noon) && s.ways.isEmpty)

        // What the app drops, it says.
        let ways = WaysStore(store: s, own: UserDefaults(suiteName: "watch-faces-own-\(UUID().uuidString)")!)
        var said = 0
        ways.changed = { said += 1 }
        ways.take(saved: [home])
        ways.take(saved: [home])
        ways.forget()
        #expect(said == 2)
    }

    // MARK: - Where the stops are

    @Test func theStarredStopsHaveTheirPlaceFromTheListOfStops() throws {
        let dir = ProcessInfo.processInfo.environment["SANTIAGO_RESOURCES"]
            ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../Santiago/Resources/Data").path
        let data = try Data(contentsOf: URL(fileURLWithPath: dir + "/Stops/platforms.bin"))
        let pack = try #require(PlatformStore.unpack(data)), bern = OutsideStop(uic: "8507000", name: "Bern")
        let pins = WatchStopPin.pins(of: [bern, OutsideStop(uic: "8000105", name: "Frankfurt")], in: pack)
        let pin = try #require(pins.first)
        #expect(pins.count == 1 && pin.stop == bern)
        #expect(abs(pin.latitude - 46.949) < 0.004 && abs(pin.longitude - 7.438) < 0.006)
    }

    @Test func theTripsCardIsAskedAnewOnlyForOtherTimes() {
        let s = store()
        #expect(!s.hasOtherTripTimes())
        s.tell([journey()])
        #expect(s.hasOtherTripTimes() && !s.hasOtherTripTimes())
        s.tell([journey(shift: 30)])
        #expect(s.hasOtherTripTimes())
        s.tell([OutsideJourney]())
        #expect(s.hasOtherTripTimes() && !s.hasOtherTripTimes())
    }

    @Test func boardAndPlaceLabelsFormatDelaysCancellationsAndWalks() {
        let dep = OutsideDeparture(
            dep: UInt32(at(7)),
            aimed: UInt32(at(4)),
            live: true,
            cancelled: false,
            category: "S",
            number: "5",
            operator: "SBB",
            to: "Bern, Weissenbühl",
            platform: "3",
            kind: .platform
        )
        #expect(WatchFaceLabels.boardCorner(first: dep, fallback: nil, stopName: "Bern", words: w, isRightToLeft: false)
            == "S5 +3 Weissenbühl")
        #expect(WatchFaceLabels.boardInline(first: dep, fallback: nil, stopName: "Bern", words: w, isRightToLeft: false)
            == ["S5 \(dep.time) +3 Weissenbühl"])
        // Old: as of when, in place of what counts less.
        #expect(WatchFaceLabels.boardCorner(
            first: dep, fallback: nil, stopName: "Bern", words: w, isRightToLeft: false, age: "As of 14:05"
        ) == "S5 · As of 14:05")
        #expect(WatchFaceLabels.boardInline(
            first: dep, fallback: nil, stopName: "Bern", words: w, isRightToLeft: false, age: "As of 14:05"
        ) == ["S5 \(dep.time) +3 Weissenbühl · As of 14:05", "S5 \(dep.time) · As of 14:05"])

        var cancelled = dep
        cancelled.cancelled = true
        #expect(WatchFaceLabels.boardCorner(
            first: nil,
            fallback: cancelled,
            stopName: "Bern",
            words: w,
            isRightToLeft: false
        )
            == "S5 Cancelled")
        #expect(WatchFaceLabels.boardCorner(
            first: nil,
            fallback: nil,
            stopName: "Bern, Bahnhof",
            words: w,
            isRightToLeft: false
        )
            == "Bahnhof")

        let ride = OutsideWay.Ride(
            dep: at(19),
            category: "S",
            number: "15",
            operator: "SBB",
            toward: "Rapperswil",
            stop: "Stettbach"
        )
        let rideWay = OutsideWay(leave: at(13), arrive: at(52), ride: ride)
        let walkWay = OutsideWay(leave: noon, arrive: at(11))
        #expect(WatchFaceLabels
            .placeCorner(title: "Home", way: rideWay, words: w, isRightToLeft: false) == "Home · S15")
        #expect(WatchFaceLabels
            .placeCorner(title: "Home", way: walkWay, words: w, isRightToLeft: false) == "Home · Walk")
        #expect(WatchFaceLabels.placeCorner(title: "Home", way: nil, words: w, isRightToLeft: false) == "Home")
        #expect(WatchFaceLabels
            .placeInline(title: "Home", way: walkWay, words: w, isRightToLeft: false) == ["Home · 11 min"])
        #expect(WatchFaceLabels.placeCorner(
            title: "Home", way: rideWay, words: w, isRightToLeft: false, age: "As of 14:05"
        ) == "Home · As of 14:05")
        let leave = OutsideClock.hm(Date(timeIntervalSince1970: at(13)))
        #expect(WatchFaceLabels.placeInline(
            title: "Home", way: rideWay, words: w, isRightToLeft: false, age: "As of 14:05"
        ) == ["Home \(leave) · S15 · As of 14:05", "Home \(leave) · As of 14:05"])
    }

    // MARK: - OutsideStore watch helpers (no PlatformPack needed)

    @Test func outsideStoreResolvesKnownStopsAndRespectsLock() {
        let s = store(open: true)
        let bern = OutsideStop(uic: "8507000", name: "Bern")
        let uster = OutsideStop(uic: "8503125", name: "Uster")
        let basel = OutsideStop(uic: "8500010", name: "Basel SBB")

        #expect(s.tell(stops: [bern]))
        #expect(!s.tell(stops: [bern])) // unchanged
        s.remember(uster)
        s.rememberKnown(basel)

        #expect(s.knownStop(uic: "8507000") == bern)
        #expect(s.knownStop(uic: "8503125") == uster)
        #expect(s.knownStop(uic: "8500010") == basel)
        #expect(s.knownStop(uic: "8501008") == nil)

        // Cap remembered stops at maxKnownStops.
        for i in 0 ..< 25 {
            s.rememberKnown(OutsideStop(uic: "\(8_500_100 + i)", name: "Stop \(i)"))
        }
        #expect(s.knownStop(uic: "8500124")?.name == "Stop 24")
        #expect(s.knownStop(uic: "8500100") == nil)

        // Locked store refuses reads and writes.
        let locked = store(open: false)
        #expect(!locked.tell(stops: [bern]))
        #expect(!locked.tell(stopPins: [WatchStopPin(stop: bern, latitude: 46.949, longitude: 7.439)]))
        locked.rememberKnown(basel)
        #expect(locked.starredStops.isEmpty && locked.stopPins.isEmpty && locked.knownStop(uic: "8500010") == nil)
    }

    @Test func platformStoreFindsPackInContainingAppBundleForExtension() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appending(path: "watch-pack-bundle-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let appDir = root.appending(path: "SantiagoWatch.app")
        let extDir = appDir.appending(path: "PlugIns/SantiagoWatchWidgets.appex")
        try fm.createDirectory(at: extDir, withIntermediateDirectories: true)
        let plist = Data("<?xml version=\"1.0\" encoding=\"UTF-8\"?><plist version=\"1.0\"><dict><key>CFBundleIdentifier</key><string>test.bundle</string></dict></plist>"
            .utf8)
        try plist.write(to: appDir.appending(path: "Info.plist"))
        try plist.write(to: extDir.appending(path: "Info.plist"))
        let expected = appDir.appending(path: "platforms.bin")
        try Data("PLF2".utf8).write(to: expected)

        let extBundle = try #require(Bundle(url: extDir))
        let found = try #require(PlatformStore.resourceURL(in: extBundle))
        #expect(found.resolvingSymlinksInPath() == expected.resolvingSymlinksInPath())
    }
}
