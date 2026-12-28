import Foundation

/// A dictionary with room for so many: what was set longest ago goes first. For what is remembered only to save asking again.
nonisolated struct Limited<Key: Hashable, Value> {
    let limit: Int
    private var values: [Key: Value] = [:]
    /// Oldest first.
    private var order: [Key] = []

    init(_ limit: Int) {
        self.limit = max(1, limit)
    }

    var count: Int { values.count }

    subscript(key: Key) -> Value? {
        get { values[key] }
        set {
            if values[key] != nil { order.removeAll { $0 == key } }
            values[key] = newValue
            guard newValue != nil else { return }
            order.append(key)
            if order.count > limit { values[order.removeFirst()] = nil }
        }
    }
}

nonisolated extension Limited: Sendable where Key: Sendable, Value: Sendable {}
