import CoreLocation
import Foundation

/// What the phone's own sensors say about the level the traveller is on, for the map (docs/world-levels.md, "Which level is shown"). They are asked twice a second while a followed step is at a station with a
/// model and somebody looks at the map. They know how far up or down one has gone and not where that began: that is the journey's to say.
final class LevelListener {
    /// Where the journey has them now.
    nonisolated struct Start: Sendable {
        /// Which walk or wait it is: each is begun once.
        var key: String
        var level: Double, place: CLLocationCoordinate2D
        /// They wait at a platform: nobody counts their steps there.
        var isWaiting = false
    }
    /// The phone's position and compass, as they were last.
    struct Reading { var fix: CLLocation?, heading: Double?, accuracy: Double? }

    /// What it asks for at each turn: whether somebody looks at the map, where the journey has them, and the last reading.
    struct Asks {
        var isSeen: () -> Bool = { false }
        var start: () -> Start? = { nil }
        var reading: () -> Reading = { Reading() }
    }
    var asks = Asks()
    /// It has listened: `level` is what it heard.
    var heard: () -> Void = {}
    /// nil: they are sure of none.
    private(set) var level: Double?

    private let indoors: IndoorNavigator, access: MotionAccess, model: @Sendable (_ key: String) async throws -> Station3D.Model
    private var key: String?, turns: Task<Void, Never>?, session: IndoorSession?, fed: (fix: Date?, heading: Double?) = (nil, nil)

    /// How sure the sensors have to be of a level to be asked at all.
    private static let sure = 0.75
    /// Between two looks, and until a model that did not come is asked for again.
    private static let every = Duration.milliseconds(500), again = Duration.seconds(20)

    init(indoors: IndoorNavigator, access: MotionAccess, model: @escaping @Sendable (_ key: String) async throws -> Station3D.Model) { (self.indoors, self.access, self.model) = (indoors, access, model) }

    /// - Parameter key: the station the followed step is at; nil: at none
    func listen(at key: String?, day: String?) {
        // (a plan has no ways the sensors could follow; and nobody is asked for a permission on their way)
        let key = key.flatMap { StationLayout.isKey($0) || !access.isGiven() ? nil : $0 }
        guard key != self.key else { return }
        self.key = key
        turns?.cancel()
        (turns, level, session, fed) = (nil, nil, nil, (nil, nil))
        guard let key else {
            // (what is known of them stays for a while, but nothing counts sixty times a second for it)
            indoors.still(true, by: self)
            indoors.closed(by: self)
            return
        }
        turns = Task { [weak self, model] in
            var m: Station3D.Model?
            while !Task.isCancelled {
                if m == nil { m = try? await model(key) }
                guard !Task.isCancelled else { return }
                if let m { await self?.turn(m, day: day) }
                try? await Task.sleep(for: m == nil ? Self.again : Self.every)
            }
        }
    }

    /// One look.
    func turn(_ m: Station3D.Model, day: String?) async {
        guard asks.isSeen(), !indoors.isResting else { return }
        let start = asks.start()
        if !indoors.isOpen(for: self) {
            // (the station's 3D view has the sensors, or had them: once it is closed they are the map's again, and know what they learnt there)
            (session, level) = (nil, nil)
            guard !indoors.isTaken else { return }
            let opened = await indoors.opened(m, day: day, by: self, isStill: start?.isWaiting == true)
            guard !Task.isCancelled else { return }
            session = opened
        }
        guard let session else { return }
        indoors.still(start?.isWaiting == true, by: self)
        let now = asks.reading()
        if let fix = now.fix, fix.timestamp != fed.fix, -fix.timestamp.timeIntervalSinceNow < 60 { fed.fix = fix.timestamp; indoors.feed(fix) }
        if let h = now.heading, h != fed.heading { fed.heading = h; indoors.feed(heading: h, accuracy: now.accuracy) }
        if let start { await session.start(level: start.level, at: m.toLocal(start.place), key: start.key) }
        let l = await session.level(now: ProcessInfo.processInfo.systemUptime, over: Self.sure)
        // (another station by now, or none: this is no answer to that)
        guard !Task.isCancelled else { return }
        level = l
        heard()
    }
}
