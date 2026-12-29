#if DEBUG
    import Foundation

    /// `SANTIAGO_SCENE` takes the app to a page with made-up news, for `scripts/watch.sh shot <scene> out.png`.
    enum WatchScene {
        static func run(_ model: WatchModel) {
            guard let scene = ProcessInfo.processInfo.environment["SANTIAGO_SCENE"] else { return }
            let now = Date.now.timeIntervalSince1970
            model.take(.sample(now: now))
            switch scene {
            case "trip": model.path = [.trip]
            case "trip-own":
                model.trip.start(.sample(now: now))
                model.path = [.trip]
            case "board": model.path = [.board(OutsideStop(uic: "8507000", name: "Bern"))]
            case "ways": if let p = model.place(OutsidePlace.home) { model.path = [.ways(p)] }
            case "way": model.path = [.way(.sample(now: now))]
            case "search": model.path = [.search]
            case let s where s.hasPrefix("faces:"): FaceScenes.show(String(s.dropFirst(6)))
            default: break
            }
        }
    }

    extension WatchNews {
        static func sample(now: Double) -> WatchNews {
            var state = OutsideState.none
            state.places = [
                OutsidePlace(id: "home", role: .home, title: state.words.home, detail: "Uster", symbol: "house"),
                OutsidePlace(id: "work", role: .work, title: state.words.work, detail: "Bern", symbol: "briefcase"),
            ]
            return WatchNews(
                at: now,
                state: state,
                words: .own,
                spots: [
                    "home": WatchSpot(latitude: 47.3509, longitude: 8.7179),
                    "work": WatchSpot(latitude: 46.9490, longitude: 7.4390),
                ],
                journeys: [.sample(now: now)],
                stops: [OutsideStop(uic: "8507000", name: "Bern")]
            )
        }
    }
#endif
