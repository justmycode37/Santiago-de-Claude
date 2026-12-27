import SwiftUI
import Testing
@testable import Santiago

/// What the widgets and the share sheet show of what they were told.
struct OutsideViewsTests {
    private var state: OutsideState {
        var s = OutsideState.none
        s.places = [OutsidePlace(id: OutsidePlace.home, role: .home, title: "Home", detail: "Kramgasse 49, Bern", symbol: AppSymbol.house),
                    OutsidePlace(id: "m1", role: .star, title: "Climbing", detail: "", symbol: "dumbbell.fill")]
        return s
    }

    @Test func aChosenPlaceThatIsGoneSaysSo() {
        let w = state.words
        #expect(PlaceShown.list(state, chosen: [], limit: 4).map(\.title) == ["Home", w.work, "Climbing"])
        let gone = PlaceShown.list(state, chosen: ["m2"], limit: 1)
        #expect(gone.map(\.title) == [w.gone] && gone.first?.isSet == false && gone.first?.link == .saved("m2"))
        #expect(PlaceShown.list(state, chosen: ["m1", "m2", OutsidePlace.home], limit: 4).map(\.title) == ["Climbing", w.gone, "Home"])
        #expect(PlaceShown.list(state, chosen: [OutsidePlace.work], limit: 1).first?.link == .work, "not set: a tap asks for it")
    }

    @Test func onlyNamesThatTellOfYouAreHidden() {
        #expect(PlaceShown.list(state, chosen: [], limit: 4).map(\.isPrivate) == [false, false, true])
        let bern = OutsideStop(uic: "8507000", name: "Bern")
        #expect(BoardShown(stop: bern, board: nil, words: .own, now: .now, isPrivate: true).isPrivate)
        #expect(!BoardShown(stop: nil, board: nil, words: .own, now: .now, isPrivate: true).isPrivate && !BoardShown(stop: bern, board: nil, words: .own, now: .now).isPrivate)
    }

    /// iOS cuts a Live Activity at 160 points, on the narrow iPhones and with large text too.
    @Test(arguments: [343.0, 374]) @MainActor func noCardOfATripIsCutOff(width: Double) {
        for s in TripSample.all {
            for size in [DynamicTypeSize.large, .accessibility5] {
                let card = UIHostingController(rootView: TripLockCard(now: s.now, words: .own(destination: "Uster"), isStale: s.isStale).environment(\.dynamicTypeSize, size))
                card.safeAreaRegions = []
                let height = card.sizeThatFits(in: CGSize(width: width, height: 1000)).height
                #expect(height > 60 && height <= 160, "\(s.name) at \(size): \(height)")
            }
        }
    }

    /// The card is the opened island: black and in its colours by day too.
    @Test @MainActor func theCardOfATripIsTheSameByDayAndByNight() throws {
        let s = try #require(TripSample.all.first { $0.name == "hours" }) // (nothing in it moves)
        func picture(_ look: ColorScheme) throws -> Data {
            let r = ImageRenderer(content: TripLockCard(now: s.now, words: .own(destination: "Uster"), isStale: false).frame(width: 370).background(TripGround.color).environment(\.colorScheme, look))
            return try #require(r.uiImage?.pngData())
        }
        #expect(try picture(.light) == picture(.dark))
    }

    private func share() -> (ShareModel, OutsideStore) {
        let store = OutsideStore(defaults: UserDefaults(suiteName: "outside-share-\(UUID().uuidString)")!)
        return (ShareModel(store: store) {}, store)
    }

    @Test func noMoreOfASharedTextIsKeptThanIsRead() {
        let (m, store) = share()
        m.found(.init(title: "Kunsthaus", text: "Kramgasse 49, 3011 Bern\n" + String(repeating: "a", count: 20000)))
        m.plan()
        let kept = store.takeWaiting(now: .now)
        #expect(kept?.text?.count == SharedPlace.maxField && kept?.title == "Kunsthaus" && kept?.url == nil)
    }

    @Test func itDoesNotReadForEver() {
        let (m, _) = share()
        m.giveUp()
        #expect(m.phase == .nothing)
        m.found(.init(text: "Kramgasse 49, 3011 Bern"))
        guard case .place = m.phase else { Issue.record("a late place is shown"); return }
        m.giveUp()
        #expect(m.phase != .nothing)
    }
}
