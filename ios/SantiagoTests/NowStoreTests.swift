import CoreLocation
import XCTest
@testable import Santiago

/// The Now page's cards from end to end, with an engine that answers from the test: one plan a card, and no more than needed.
@MainActor
final class NowStoreTests: XCTestCase {
    private nonisolated final class Answers: @unchecked Sendable {
        private let lock = NSLock()
        private var _asked: [Kante_V1_PlanRequest] = []
        var asked: [Kante_V1_PlanRequest] { get { lock.withLock { _asked } } set { lock.withLock { _asked = newValue } } }
        var plan: (Kante_V1_PlanRequest) throws -> [Kante_V1_Journey] = { _ in [Fx.direct("a", dep: 10), Fx.direct("b", dep: 40)] }
        var now = Date(kante: Fx.noon), isOnline = true
        var engine: JourneyEngine {
            JourneyEngine(known: { nil }, ready: { nil }, plan: { r in
                self.lock.withLock { self._asked.append(r) }
                return .with { a in a.journeys = (try? self.plan(r)) ?? [] }
            }, walk: { _ in throw KanteError(reason: .down) }, trip: { _ in throw KanteError(reason: .down) },
            saveShare: { _ in throw KanteError(reason: .down) }, share: { _ in throw KanteError(reason: .down) })
        }
    }
    private nonisolated struct Down: Error {}

    private var app: AppModel!, search: SearchStore!, defaults: UserDefaults!
    private let answers = Answers(), suite = "now-store-tests"

    override func setUp() async throws {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        search = SearchStore(history: SearchHistory(defaults: defaults), saved: SavedPlaces(defaults: defaults))
        search.saved.setRole(.home, place("Home street", 46.9527, 7.4525))
        search.saved.setRole(.work, place("Work street", 46.9466, 7.4641))
        app.location.simulate(.init(latitude: 46.9490, longitude: 7.4390))
    }
    override func tearDown() async throws { defaults.removePersistentDomain(forName: suite) }

    private func place(_ name: String, _ lat: Double, _ lon: Double) -> HistoryPlace {
        HistoryPlace(title: name, sub: "", kind: "address", origin: "address", lat: lat, lon: lon, kanteID: nil)
    }
    private func newStore() -> NowStore {
        let answers = answers
        return NowStore(app: app, search: search, engine: answers.engine, shelter: .empty, defaults: defaults,
                        savedJourneys: SavedJourneyStore(defaults: defaults), now: { answers.now }, online: { answers.isOnline })
    }
    private func pass(_ minutes: Double) { answers.now += minutes * 60 }
    private func next(_ s: NowStore, _ i: Int = 0) -> NowOption? { NowOption.next(s.cards[i].options, now: answers.now.timeIntervalSince1970) }

    func testOnePlanACardAndTheWalkCounts() async {
        let s = newStore()
        s.update()
        await s.refresh()
        XCTAssertEqual(s.cards.map(\.id), ["home", "work"])
        XCTAssertEqual(answers.asked.count, 2)
        XCTAssertFalse(answers.asked[0].hasTime, "leaving now")
        let o = next(s)
        XCTAssertEqual(o.flatMap { NowOption.minutes($0.leave, now: answers.now.timeIntervalSince1970) }, 7, "the train leaves in ten, the walk to it in seven")
        XCTAssertEqual(o?.line?.category, "IC")
        XCTAssertEqual(o?.platform, "Platform 7")
    }

    func testItIsNotAskedWhileItIsFresh() async {
        let s = newStore()
        s.update()
        await s.refresh()
        pass(1)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 2)
        pass(1)
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 4)
        await s.refresh(all: true)
        XCTAssertEqual(answers.asked.count, 6, "pulled down: at once")
    }

    func testSomewhereElseOrWithOtherSettingsItIsAskedAgain() async {
        let s = newStore()
        s.update()
        await s.refresh()
        pass(0.5)
        app.location.simulate(.init(latitude: 46.9440, longitude: 7.4390))
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 4)
        app.settings.settings.stepFree = true
        await s.refresh()
        XCTAssertEqual(answers.asked.count, 6)
        XCTAssertEqual(answers.asked.last?.options.stairs, .never)
    }

    func testTheNextOneWhenTheFirstHasGone() async {
        let s = newStore()
        s.update()
        await s.refresh()
        pass(9)
        XCTAssertEqual(next(s)?.leave, Double(Fx.at(37)))
    }

    func testLateAndCancelled() async {
        answers.plan = { _ in
            var off = Fx.direct("a", dep: 5)
            off.legs[1].ride.cancelled = true
            var late = Fx.direct("b", dep: 10, late: 4)
            late.legs[1].ride.from.live = true
            return [off, late]
        }
        let s = newStore()
        s.update()
        await s.refresh()
        XCTAssertEqual(next(s)?.late, 4)
        XCTAssertEqual(next(s)?.arrive, Double(Fx.at(70)))
    }

    func testWithoutAConnectionTheLastOnesKnownStay() async {
        let s = newStore()
        s.update()
        await s.refresh()
        answers.isOnline = false
        pass(3)
        let later = newStore() // (the app was closed meanwhile)
        later.update()
        await later.refresh()
        XCTAssertEqual(answers.asked.count, 2, "nothing is asked")
        XCTAssertEqual(later.cards[0].asked, Double(Fx.noon))
        XCTAssertNotNil(next(later))
        // from somewhere else they say nothing
        app.location.simulate(.init(latitude: 47.3779, longitude: 8.5403))
        let away = newStore()
        away.update()
        XCTAssertTrue(away.cards.allSatisfy(\.options.isEmpty))
    }

    func testWithoutAPositionNothingIsAsked() async {
        app = AppModel(settings: SettingsStore(defaults: defaults), kante: KanteClient(baseURL: nil))
        let s = newStore()
        s.update()
        await s.refresh()
        XCTAssertNil(s.here)
        XCTAssertEqual(answers.asked.count, 0)
    }

    func testWhatIsRemovedLeavesNothingBehind() async {
        let s = newStore()
        s.update()
        await s.refresh()
        search.saved.remove(search.saved.list[0].id)
        s.forget("home")
        XCTAssertEqual(s.cards.map(\.id), ["work"])
        s.update()
        XCTAssertEqual(s.cards.map(\.id), ["work"])
        let again = newStore()
        XCTAssertEqual(again.missing, [.home])
        XCTAssertFalse(String(decoding: defaults.data(forKey: NowStore.key) ?? Data(), as: UTF8.self).contains("home"))
    }
}
