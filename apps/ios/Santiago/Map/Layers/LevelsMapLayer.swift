import CoreLocation
import UIKit

/// The levels of the station the map is near (docs/world-levels.md). The map's engine has them, draws them and decides which one is shown; it hears from here what the
/// journey does there, what the phone's sensors say of the level and what was chosen, and says what there is to choose from.
final class LevelsMapLayer: MapLayer {
    private let app: AppModel, tracking: TrackingStore, listener: LevelListener
    private var surface: MapSurface?
    private var levels: MapLevels { app.map.levels }

    /// - Parameter model: the ways the sensors are followed on (the tests have their own)
    init(
        app: AppModel,
        tracking: TrackingStore,
        indoors: IndoorNavigator = .shared,
        access: MotionAccess = .phone,
        model: @escaping @Sendable (_ key: String) async throws -> Station3D.Model = {
            try await Station3DLoader.shared.model($0)
        }
    ) {
        (self.app, self.tracking) = (app, tracking)
        listener = LevelListener(indoors: indoors, access: access, model: model)
    }

    func attach(to surface: MapSurface) {
        self.surface = surface
        surface.engine.update(channel: "levels", ["on": true])
        levels.chosen = { [weak surface] in surface?.engine.update(channel: "levels.choice", ["choice": $0]) }
        listens()
        surface.observe { [weak self] in self?.read() }
        surface.observe { [weak self] in // (by itself: it goes on every second)
            guard let self else { return }
            at = tracking.place
            tell()
        }
    }
    func detach() {
        // (or the phone's sensors would run on for a map that is gone)
        listener.listen(at: nil, day: nil)
        levels.chosen = { _ in }
        surface = nil
    }

    // MARK: Where the traveller is

    private var step: LevelStep?, day: String?, at: StepPlace?
    /// So much of the step they had gone before the walk began where they left another way, metres.
    private var before = 0.0
    private struct Indoor: Encodable, Equatable { var level: Double, matched: Bool }
    /// What the engine heard last, and whether it has answered to that step.
    private var told: LevelStep?, heard: Indoor?, isAnswered = false

    /// Another journey or step.
    private func read() {
        // (all of it is asked for each time, or its news would not come)
        let followed = tracking.trip, at = tracking.currentStep, chosen = app.journeys.timeline,
            part = app.journeys.focusedPart, isAboard = tracking.isAboard
        (step, day, before) = (nil, nil, 0)
        if let t = followed, let at {
            step = LevelStep(at, of: t, isFollowed: true, isAboard: isAboard)
            before = (tracking.follower?.walkedKm(at) ?? 0) * 1000
            day = t.steps.indices.contains(at) ? t.steps[at].t0
                .map { SwissTime.date(Date(timeIntervalSince1970: $0)) } : nil
        } else if let t = chosen, let part, let i = JourneyStations.step(ofPart: part, in: t) {
            step = LevelStep(i, of: t, isFollowed: false)
        }
        tell()
    }

    private func tell() {
        guard let engine = surface?.engine else { return }
        if let at, step?.step == "\(at.i)" { step?.metres = max(0, at.kmIn * 1000 - before).rounded() }
        if step != told {
            if step?.step != told?.step || step?.followed != told?.followed { isAnswered = false }
            told = step
            engine.update(channel: "levels.play", ["play": step])
        }
        // (where they are on the station's own ways, if that is known, else what the sensors alone are sure of)
        let matched = step?.followed == true ? tracking.stationLevel : nil
        let now = (matched ?? listener.level).map { Indoor(level: $0, matched: matched != nil) }
        // (said again as long as it holds: how long that is counts)
        if now != nil || heard != nil { engine.update(channel: "levels.indoor", ["indoor": now]) }
        heard = now
        listen()
    }
    private func listen() {
        listener.listen(at: levels.here == nil ? nil : levels.station?.key, day: day)
    }

    private func listens() {
        listener.asks.isSeen = { [weak self] in self?.app.map.isSeen == true }
        listener.asks.start = { [weak self] in self?.start() }
        listener.asks.reading = { [weak self] in
            guard let l = self?.app.location else { return .init() }
            return .init(fix: l.location, heading: l.heading, accuracy: l.headingAccuracy)
        }
        listener.heard = { [weak self] in self?.tell() }
    }
    /// The walk or wait the sensors begin with: from where they got off, if that is known soon enough.
    private func start() -> LevelStep.Start? {
        guard isAnswered, let step, let here = levels.here, var start = step.start(on: here) else { return nil }
        guard let (i, off) = tracking.follower?.gotOff, "\(i + 1)" == step.step,
              let place = off.place else { return start }
        // (noticed late they have walked on since; once begun there it stays that walk)
        if offAt != off.t, tracking.now - off.t > Self.fresh { return start }
        offAt = off.t
        start.gotOff(at: place, within: off.sigma)
        return start
    }
    private var offAt: Double?
    /// So long after getting off they are still about where the vehicle let them out, s.
    private static let fresh = 15.0

    // MARK: What is seen

    func stepped() {
        guard let said = surface?.engine.hit(channel: "levels.state", at: .zero) else { return }
        isAnswered = true
        levels.take(said)
        listen()
        guard levels.level != spoken else { return }
        spoken = levels.level
        if let f = levels.station?.floor(spoken), !levels.isByHand {
            UIAccessibility.post(
                notification: .announcement,
                argument: SignedNumber.spoken(String(localized: "Level \(f.tag), \(f.said)"))
            )
        }
    }
    private var spoken: Double?
}
