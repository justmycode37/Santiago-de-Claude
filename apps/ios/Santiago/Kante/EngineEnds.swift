import Foundation

/// How often the app ended unasked with the engine open and in front, as it does when it takes too much memory: twice in a week, and it is left alone for one.
nonisolated struct EngineEnds: Codable, Equatable {
    static let key = "santiago.engine.ends", most = 2, weekS = 7 * 86400.0
    var isOpen = false, times = 0, since = 0.0, build = ""

    /// The app starts; `isOpen`: it ended with the engine open. Another build has its own chance (and to install it ended the one before).
    mutating func started(at now: Double, build: String) {
        if now - since > Self.weekS || build != self.build { self = .init(since: now, build: build) }
        if isOpen { (isOpen, times) = (false, times + 1) }
    }
    var isTooOften: Bool { times >= Self.most }

    static func read(_ d: UserDefaults) -> EngineEnds {
        d.data(forKey: key).flatMap { try? JSONDecoder().decode(
            Self.self,
            from: $0
        ) } ?? .init()
    }
    func write(_ d: UserDefaults) {
        d.set(try? JSONEncoder().encode(self), forKey: Self.key)
    }
}
