import SwiftUI

/// The station as the map's engine draws it (docs/map-engine.md, "One station by itself"): its view, what is asked of it, and how
/// far it is with that.
final class StationScene {
    /// What the buttons round it show.
    struct State: Equatable, Decodable {
        struct Lift: Equatable, Decodable { var arrow: String, now: String, to: String }
        var ready = false
        /// Why there is nothing to be seen.
        var failed: String?
        /// The number of the way that is shown.
        var way: Int?
        /// Nil with a floor or with nothing chosen: all of it.
        var step: Int?
        var floor: Double?
        var playing = false
        var firstPerson = false
        var following = false
        var lift: Lift?
        var hasBuildings = false
        var you = StationYou.Place()

        private enum CodingKeys: String, CodingKey {
            case ready, failed, way, step, floor, playing, firstPerson = "eye", following, lift, hasBuildings, you
        }
    }
    enum Deed: Encodable {
        case whole, next, previous, play, pause, locate, recentre
        case step(Int), floor(Double), eye(Bool), follow(Bool)

        func encode(to encoder: Encoder) throws {
            func say(_ key: String, _ value: some Encodable) throws {
                try [key: value].encode(to: encoder)
            }
            switch self {
            case .step(let i): try say("step", i)
            case .floor(let id): try say("floor", id)
            case .eye(let on): try say("eye", on)
            case .follow(let on): try say("follow", on)
            default: try "\(self)".encode(to: encoder)
            }
        }
    }
    private struct Way: Encodable {
        struct Step: Encodable {
            var kind: String, from: Int, to: Int, level: Double, toLevel: Double, dir: String?, turn: String?,
                seconds: Int
        }
        struct Stop: Encodable { var ref: String, name: String, mode: String }
        struct Route: Encodable {
            var points: [Station3D.XYL], dists: [Double], steps: [Step], laid: Bool, same: Bool, toStop: Stop?
        }
        var n: Int, route: Route?, stays: Bool, platform: String?
    }
    private struct How: Encodable { var all = false, buildings = false, text = 1.0 }
    private struct Do: Encodable { var n: Int, what: Deed }

    let view: MapEngineView
    private(set) var state = State()
    var onChange: (State) -> Void = { _ in }

    /// The traveller's platform, where the station is only a plan.
    private let platform: String?
    private(set) var asked = 0
    private var covered = UIEdgeInsets.zero, deeds = 0, how = How(), said = "", words: Set<String> = []

    init(key: String, isDark: Bool, textScale: Double, platform: String?, loader: Station3DLoader) {
        self.platform = platform
        view = MapEngineView(style: Self.style(isDark), station: key) { url in
            let address = url.absoluteString, own = "app:stations3d/"
            guard address.hasPrefix(own) else { return try await MapFiles.shared.file(url) }
            return (try await loader.file(String(address.dropFirst(own.count))), 200)
        }
        view.accessibilityElementsHidden = true
        view.onStep = { [weak self] in self?.look() }
        view.onState = { [weak self] state, why in
            if state == .failed { self?.failed(why ?? "") }
        }
        set { $0.text = textScale }
        say(StationWords.all)
    }

    /// What lies over its edges, in points.
    func cover(_ edges: UIEdgeInsets) {
        guard edges != covered else { return }
        covered = edges
        view.recentre(edges)
    }

    private static func style(_ isDark: Bool) -> String {
        (isDark ? MapStyle.dark : .light).rawValue
    }
    func show(dark: Bool) {
        view.show(style: Self.style(dark))
    }

    // MARK: - What it is told

    /// - Parameter stays: one goes on looking at the same place, only how to get there has changed
    func show(_ r: StationRouter.Route?, stays: Bool = false) {
        asked += 1
        let route = r.map { r in
            Way.Route(
                points: r.points, dists: r.dists,
                steps: r.steps.map {
                    .init(kind: $0.kind.rawValue, from: $0.from, to: $0.to, level: $0.level, toLevel: $0.toLevel,
                          dir: $0.dir, turn: $0.turn?.rawValue, seconds: $0.seconds)
                },
                laid: r.isLaid, same: r.same, toStop: r.toStop.map { .init(ref: $0.ref, name: $0.name, mode: $0.mode) }
            )
        }
        view.update(channel: "station.way", ["way": Way(n: asked, route: route, stays: stays, platform: platform)])
    }
    func show(_ trains: [StationVehicle]) {
        view.update(channel: "station.trains", ["trains": trains])
    }
    func show(_ fix: StationYou.Fix) {
        view.update(channel: "station.you", ["you": fix])
    }
    func set(all: Bool) {
        set { $0.all = all }
    }
    func set(buildings: Bool) {
        set { $0.buildings = buildings }
    }
    private func set(_ change: (inout How) -> Void) {
        change(&how)
        view.update(channel: "station.how", ["how": how])
    }
    func act(_ what: Deed) {
        deeds += 1
        view.update(channel: "station.do", ["do": Do(n: deeds, what: what)])
    }
    private func say(_ words: [String: String]) {
        view.update(channel: "station.words", ["words": words])
    }

    // MARK: - What it says

    private func look() {
        guard let now = view.hit(channel: "station.state", at: .zero), now != said else { return }
        said = now
        guard let new = try? JSONDecoder().decode(State.self, from: Data(now.utf8)), new != state else { return }
        let wasReady = state.ready
        state = new
        if new.ready, !wasReady { translate() }
        onChange(new)
    }
    private func failed(_ why: String) {
        state.failed = why
        onChange(state)
    }

    /// The names of the floors and places that stand there now, in the app's language.
    private func translate() {
        guard AppText.language != .english, let list = view.hit(channel: "station.words", at: .zero),
              let names = try? JSONDecoder().decode(Set<String>.self, from: Data(list.utf8)), names != words
        else { return }
        words = names
        say(names.reduce(into: StationWords.all) { all, name in
            all[name] = all[name] ?? StationRouter.placeName(name)
        })
    }
}

/// Shows it, under the controls and the card.
struct StationSceneView: UIViewRepresentable {
    let scene: StationScene
    /// What lies over its edges, in points.
    var covered: UIEdgeInsets
    /// Nothing of it is seen: the card is over all of it.
    var rests = false

    func makeUIView(context _: Context) -> MapEngineView {
        scene.view
    }

    func updateUIView(_ view: MapEngineView, context _: Context) {
        scene.cover(covered)
        view.isCovered = rests
    }
}
