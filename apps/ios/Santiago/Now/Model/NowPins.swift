import Foundation

/// A card you put on top of the Now page: Home or Work, wherever that is by then, or a place.
nonisolated struct NowPin: Codable, Hashable, Sendable {
    var kind: NowTarget.Kind
    /// Only of a `route`.
    var p: HistoryPlace?

    init(_ t: NowTarget) {
        (kind, p) = (t.kind, t.kind == .route ? t.to.rounded.cleaned(origins: SavedLog.origins) : nil)
    }

    /// The pin if it is as a stored one must be.
    var sanitized: NowPin? {
        var pin = self
        pin.p = kind == .route ? p?.cleaned(origins: SavedLog.origins) : nil
        return kind == .route && pin.p == nil ? nil : pin
    }

    /// Whether it is this card's. (A pinned place that has become your Home since is Home's.)
    func isOf(_ t: NowTarget) -> Bool {
        p.map { NowTargets.isSame($0, t.to) } ?? (kind == t.kind)
    }

    /// For one place, perhaps under two names.
    func isSame(_ o: NowPin) -> Bool {
        guard let p, let q = o.p else { return kind == o.kind }
        return NowTargets.isSame(p, q)
    }
}

/// The pinned cards, the last one pinned first: kept on the device by themselves. You put them there, so neither the history's order nor
/// "Remember searches" nor clearing the history changes them.
nonisolated struct NowPins: Sendable {
    /// What was taken away, each with its place: for "Undo".
    typealias Gone = [(at: Int, pin: NowPin)]

    private(set) var list: [NowPin] = []

    static let key = "santiago.now-pins.v1"

    static func read(_ defaults: UserDefaults) -> NowPins {
        var pins = NowPins()
        for p in Stored.read(NowPin.self, defaults: defaults, key: key).compactMap(\.sanitized)
            where !pins.list.contains(where: p.isSame) { pins.list.append(p) }
        return pins
    }
    func write(_ defaults: UserDefaults) {
        Stored.write(list, defaults: defaults, key: Self.key)
    }

    mutating func add(_ t: NowTarget) {
        remove(t)
        if let pin = NowPin(t).sanitized { list.insert(pin, at: 0) }
    }

    @discardableResult
    mutating func remove(_ t: NowTarget) -> Gone {
        let gone = list.enumerated().filter { $0.element.isOf(t) }.map { (at: $0.offset, pin: $0.element) }
        list.removeAll { $0.isOf(t) }
        return gone
    }

    /// Back where they were.
    mutating func restore(_ gone: Gone) {
        for g in gone where !list.contains(where: g.pin.isSame) { list.insert(g.pin, at: min(g.at, list.count)) }
    }
}
