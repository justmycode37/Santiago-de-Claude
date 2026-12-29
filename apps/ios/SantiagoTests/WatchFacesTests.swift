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
        #expect(WatchFaceLabels.tripCircle(badge: ahead.badge?.label, stop: j.stop(now: at(0)).name) == "S3")
        #expect(WatchFaceLabels.tripCorner(
            now: ahead,
            stop: j.stop(now: at(0)),
            says: w.noJourney,
            isRightToLeft: false
        )
            == "S3 · Münchenbuchsee")
        #expect(WatchFaceLabels.tripInline(now: ahead, says: w.noJourney, isRightToLeft: false)
            == "\(ahead.untilText!) Münchenbuchsee")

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
            == "\(changing.untilText!) Platform 7")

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
            == "IC 8 is cancelled")

        // Empty
        #expect(WatchFaceLabels.tripCorner(now: nil, stop: .init(name: ""), says: w.noJourney, isRightToLeft: false)
            == w.noJourney)
        #expect(WatchFaceLabels.tripInline(now: nil, says: w.noJourney, isRightToLeft: false) == w.noJourney)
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
            == "S5 \(dep.time) +3 Weissenbühl")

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
            .placeInline(title: "Home", way: walkWay, words: w, isRightToLeft: false) == "Home · 11 min")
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
