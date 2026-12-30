// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// After a restart of the iPhone, before the first unlock: nothing that is kept is read or written, and the same process goes on with it later.
struct FirstUnlockTests {
    init() throws {
        try RulesDoor.open()
    }

    private nonisolated final class Lock: KeptLock, @unchecked Sendable {
        var state: KeptState
        var isReal = true
        var left = 0
        init(_ s: KeptState) {
            state = s
        }
        func leave() {
            left += 1
        }
    }
    private struct Parts { let settings: SettingsStore, places: SavedPlaces, addons: Addons, fares: FareStore }

    private func defaults() -> UserDefaults {
        let name = "first-unlock-\(UUID().uuidString)", d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }
    private func parts(_ d: UserDefaults) -> Parts {
        Parts(
            settings: SettingsStore(defaults: d),
            places: SavedPlaces(defaults: d),
            addons: Addons(defaults: d),
            fares: FareStore(defaults: d)
        )
    }
    private func used() -> UserDefaults {
        let d = defaults(), p = parts(d)
        p.settings.settings.wheelchair = true
        p.places.setRole(
            .home,
            HistoryPlace(
                title: "Kramgasse 12",
                sub: "3011 Bern",
                kind: "address",
                origin: "address",
                lat: 46.9478,
                lon: 7.4512,
                kanteID: nil
            )
        )
        p.addons.install(.events)
        p.fares.keeping = { true }
        let at = SwissDate.iso(Date(timeIntervalSince1970: 1_800_000_000))
        let trip = FareSubject(from: "Bern", to: "Thun", departure: at, rides: [["IC", "Bern", "Thun", at]])
        p.fares.confirm(trip, fare: 10, halfFare: 5)
        return d
    }
    private static let keys = [SettingsStore.key, SavedPlaces.key, Addons.key, FareStore.tripsKey]
    private func kept(_ d: UserDefaults) -> [Data?] {
        Self.keys.map { d.data(forKey: $0) }
    }

    // MARK: The stores

    @Test func theStoresAreMadeAfterTheUnlockWithTheRealData() async {
        let d = used(), before = kept(d), lock = Lock(.locked)
        #expect(before.allSatisfy { $0 != nil })
        var made = 0
        let start = WhenUnlocked(lock, every: .milliseconds(5)) { made += 1; return parts(d) }
        for _ in 0 ..< 30 { start.look() }
        #expect(start.value == nil && !start.isStuck && made == 0 && lock.left == 0 && kept(d) == before)
        lock.state = .open
        let p = await start.ready()
        #expect(p.settings.settings.wheelchair && p.places.get(.home) != nil && p.addons.isEnabled(.events) && p.fares
            .trips.count == 1)
        start.look()
        #expect(made == 1 && lock.left == 1 && kept(d) == before)
    }

    @Test func aNormalStartWaitsForNothing() {
        let lock = Lock(.open), start = WhenUnlocked(lock) { 1 }
        #expect(start.value == 1 && lock.left == 1)
    }

    /// Unlocked, but this process still has the empty defaults of before: nothing is made of them.
    @Test func defaultsThatStayEmptyAreNotBelieved() {
        let lock = Lock(.locked), start = WhenUnlocked(lock, every: .seconds(60)) { 1 }
        lock.state = .empty
        for _ in 0 ..< 40 { start.look() }
        #expect(start.value == nil && start.isStuck && lock.left == 0)
        lock.state = .open
        start.look()
        #expect(start.value == 1 && !start.isStuck)
    }

    /// Started unlocked, and what must be in the defaults is not: they are gone, and the app starts anew after a moment.
    @Test func defaultsThatAreGoneDoNotStopTheApp() {
        let lock = Lock(.empty), start = WhenUnlocked(lock, every: .seconds(60)) { 1 }
        #expect(start.value == nil)
        for _ in 0 ..< 20 { start.look() }
        #expect(start.value == 1 && lock.left == 1)
    }

    /// A file that stays refused on an iPhone in use: the app opens after 3 s, but never on defaults that may be the empty ones of before.
    @Test func aFileThatStaysRefusedDoesNotKeepTheAppShut() {
        func start(_ lock: Lock, _ unlocked: @escaping () -> Bool?) -> WhenUnlocked<Int> {
            WhenUnlocked(
                lock,
                every: .seconds(60),
                isUnlocked: unlocked,
                make: { 1 }
            )
        }
        // not to be said (the app is not in front): it waits
        let waiting = start(Lock(.locked)) { nil }
        for _ in 0 ..< 40 { waiting.look() }
        #expect(waiting.value == nil && !waiting.isStuck)
        // in use from the start, also where the defaults have no sign (an update)
        let plain = Lock(.locked), used = start(plain) { true }
        plain.isReal = false
        for _ in 0 ..< 14 { used.look() }
        #expect(used.value == nil)
        used.look()
        #expect(used.value == 1 && plain.left == 1)
        // it was really locked before
        for isReal in [true, false] {
            let lock = Lock(.locked)
            var unlocked = false
            let s = start(lock) { unlocked }
            lock.isReal = isReal
            for _ in 0 ..< 40 { s.look() }
            #expect(s.value == nil && !s.isStuck)
            unlocked = true
            for _ in 0 ..< 15 { s.look() }
            #expect(s.value == (isReal ? 1 : nil) && s.isStuck == !isReal && lock.left == (isReal ? 1 : 0))
        }
    }

    /// Started before the unlock and asleep before the second look: how it was at the beginning is not known, so empty defaults are not believed.
    @Test func whoSleptAtTheBeginningBelievesOnlyRealDefaults() {
        for isReal in [true, false] {
            let lock = Lock(.locked), s = WhenUnlocked(
                lock,
                every: .seconds(60),
                atOnce: .zero,
                isUnlocked: { true },
                make: { 1 }
            )
            lock.isReal = isReal
            for _ in 0 ..< 15 { s.look() }
            #expect(s.value == (isReal ? 1 : nil) && s.isStuck == !isReal && lock.left == (isReal ? 1 : 0))
        }
    }

    /// The app's own storage is itself again and the group's is not yet: nothing is made, and the group's gets no sign that would open it empty.
    @Test func theGroupIsWaitedForToo() {
        let d = defaults(), group = Lock(.locked), own = Lock(.locked), outside = OutsideStore(
            defaults: d,
            lock: group
        ),
            bern = OutsideStop(
                uic: "8507000",
                name: "Bern"
            )
        OutsideStore(defaults: d).remember(bern)
        let start = WhenUnlocked(AllUnlocked([own, group]), every: .seconds(60)) { outside.remember(OutsideStop(
            uic: "8507100",
            name: "Thun"
        )); return 1 }
        own.state = .open
        start.look()
        group.state = .empty
        for _ in 0 ..< 40 { start.look() }
        #expect(start.value == nil && start.isStuck && own.left == 0 && group.left == 0 && OutsideStore(defaults: d)
            .lastStop == bern)
        group.state = .open
        start.look()
        #expect(start.value == 1 && own.left == 1 && group.left == 1 && outside.lastStop?.name == "Thun")
        #expect(AllUnlocked([Lock(.open), Lock(.open)]).state == .open && AllUnlocked([Lock(.empty), Lock(.locked)])
            .state == .locked)
        group.isReal = false
        #expect(!AllUnlocked([own, group]).isReal)
    }

    // MARK: The lock

    private func lock(mark: Int32, preferences: Int32, _ d: UserDefaults) -> FirstUnlock {
        let m = URL(filePath: "/first-unlock/unlocked")
        return FirstUnlock(
            mark: m,
            preferences: URL(filePath: "/first-unlock/x.plist"),
            defaults: d,
            attempt: { $0 == m ? mark : preferences }
        )
    }

    @Test func whatTheFilesSay() {
        let d = defaults(), signed = defaults()
        signed.set(true, forKey: FirstUnlock.sign)
        #expect(lock(mark: EPERM, preferences: 0, signed).state == .locked)
        #expect(lock(mark: 0, preferences: 0, signed).state == .open)
        #expect(lock(mark: 0, preferences: 0, d).state == .empty)
        // the first start ever; and the first one after an update, unlocked and not
        #expect(lock(mark: ENOENT, preferences: ENOENT, d).state == .open)
        #expect(lock(mark: ENOENT, preferences: 0, d).state == .open)
        #expect(lock(mark: ENOENT, preferences: EPERM, d).state == .locked)
    }

    /// The first start after an update, begun before the unlock: no mark and no sign, but the file knows what must be there.
    @Test func withoutAMarkTheDefaultsMustHaveWhatIsInTheirFile() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "first-unlock-\(UUID().uuidString)"),
            file = folder.appending(path: "x.plist"), d = defaults()
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let l = FirstUnlock(mark: folder.appending(path: "unlocked"), preferences: file, defaults: d)
        func write(_ values: [String: Any]) throws {
            try PropertyListSerialization.data(
                fromPropertyList: values,
                format: .binary,
                options: 0
            ).write(to: file)
        }
        try write(["AppleLanguages": ["de"]])
        #expect(l.state == .open)
        try write(["AppleLanguages": ["de"], SettingsStore.key: Data([1])])
        #expect(l.state == .empty)
        d.set(Data([1]), forKey: SettingsStore.key)
        #expect(l.state == .open)
    }

    @Test func theMarkIsLeftWithItsSign() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "first-unlock-\(UUID().uuidString)"),
            d = defaults()
        defer { try? FileManager.default.removeItem(at: folder) }
        let l = FirstUnlock(
            mark: folder.appending(path: "a/unlocked"),
            preferences: folder.appending(path: "x.plist"),
            defaults: d
        )
        #expect(l.state == .open)
        l.leave()
        #expect(FileManager.default.fileExists(atPath: l.mark.path) && d.bool(forKey: FirstUnlock.sign) && l
            .state == .open)
        d.removeObject(forKey: FirstUnlock.sign)
        #expect(l.state == .empty)
    }

    // MARK: The widgets' values

    @Test func theWidgetsNeitherReadNorWriteBeforeTheUnlock() {
        let d = defaults(), lock = Lock(.locked), s = OutsideStore(defaults: d, lock: lock),
            open = OutsideStore(defaults: d)
        let bern = OutsideStop(uic: "8507000", name: "Bern"), thun = OutsideStop(uic: "8507100", name: "Thun")
        open.remember(bern)
        open.keep(KeptBoard(tried: .now), of: bern.uic)
        #expect(!s.isOpen && s.lastStop == nil && s.board(of: bern.uic) == nil && s.told == nil)
        s.remember(thun)
        s.keep(KeptBoard(tried: .now), of: thun.uic)
        s.tell(.none)
        s.forgetStops()
        #expect(open.lastStop == bern && open.board(of: bern.uic) != nil && open.board(of: thun.uic) == nil && open
            .told == nil)
        lock.state = .open
        #expect(s.isOpen && s.lastStop == bern)
    }
}
