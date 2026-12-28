/// A few values by name: where there are more, the one not asked for the longest goes first.
nonisolated struct RecentValues<Value> {
    let limit: Int
    private var values: [String: Value] = [:]
    /// The names, the one asked for last at the end.
    private var order: [String] = []

    init(limit: Int) {
        self.limit = max(1, limit)
    }

    var count: Int { values.count }

    subscript(name: String) -> Value? {
        mutating get {
            guard let v = values[name] else { return nil }
            used(name)
            return v
        }
        set {
            guard let newValue else {
                values[name] = nil
                order.removeAll { $0 == name }
                return
            }
            values[name] = newValue
            used(name)
            while order.count > limit { values[order.removeFirst()] = nil }
        }
    }
    private mutating func used(_ name: String) {
        order.removeAll { $0 == name }
        order.append(name)
    }

    /// Lets go of all but some.
    mutating func letGo(keeping keeps: (String) -> Bool = { _ in false }) {
        order.removeAll { !keeps($0) }
        values = values.filter { keeps($0.key) }
    }
}
