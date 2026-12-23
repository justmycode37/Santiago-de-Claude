import CoreGraphics

/// Which of the vehicles' badges and signs are seen where they would lie over each other.
nonisolated enum VehicleWords {
    struct Label {
        var id: String, box: CGRect, isFirst = false
        /// The badge a sign stands over: it goes with it, and is not in its way.
        var over = ""
    }

    /// Badges go before signs, the chosen vehicle before all, then what is seen already, then what is nearer. One that is not seen yet needs a
    /// little more room than itself: nothing comes and goes at every step.
    /// - Parameter allBadges: badges may lie over each other, as on the flat map; signs never
    static func free(_ badges: [Label], _ signs: [Label], shown: Set<String>, allBadges: Bool) -> Set<String> {
        var out: Set<String> = [], taken: [(id: String, box: CGRect)] = []
        func rank(_ l: Label) -> Int { l.isFirst ? 0 : shown.contains(l.id) ? 1 : 2 }
        func sorted(_ all: [Label]) -> [Label] { all.sorted { (rank($0), -$0.box.maxY, $0.id) < (rank($1), -$1.box.maxY, $1.id) } }
        func add(_ l: Label, always: Bool) {
            let room = shown.contains(l.id) ? l.box : l.box.insetBy(dx: -8, dy: -4)
            guard always || !taken.contains(where: { $0.id != l.over && $0.box.intersects(room) }) else { return }
            out.insert(l.id)
            taken.append((l.id, l.box))
        }
        for l in sorted(badges) { add(l, always: allBadges || l.isFirst) }
        for l in sorted(signs) where out.contains(l.over) { add(l, always: l.isFirst) }
        return out
    }
}
